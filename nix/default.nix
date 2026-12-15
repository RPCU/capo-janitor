{
  pkgs ? import ./nixpkgs.nix,
  sources ? import ../npins,
}:
let
  # Upstream source, pinned by npins. Update with `npins update`.
  upstreamSrc = sources.capi-janitor-openstack-go;

  # Go toolchain matching upstream's go.mod (`go 1.X.Y`): pick nixpkgs' go_1_X
  # and fail early with a clear message if it is older than required, instead
  # of the opaque "go.mod requires go >= ..." from inside the vendor build.
  goModVersion = builtins.head (
    builtins.concatMap (
      l:
      let
        m = builtins.match "go ([0-9.]+).*" l;
      in
      if m == null then [ ] else m
    ) (pkgs.lib.splitString "\n" (builtins.readFile "${upstreamSrc}/go.mod"))
  );
  goFor =
    p:
    let
      attr = "go_" + builtins.replaceStrings [ "." ] [ "_" ] (pkgs.lib.versions.majorMinor goModVersion);
      go = p.${attr} or p.go;
    in
    if pkgs.lib.versionAtLeast go.version goModVersion then
      go
    else
      throw "upstream go.mod requires Go ${goModVersion}, pinned nixpkgs has ${go.version}; run `npins update nixpkgs`";

  # Build the manager binary for a given package set (native or cross).
  buildManager =
    p:
    (p.buildGoModule.override { go = goFor p.buildPackages; }) {
      pname = "capi-janitor-openstack-go";
      version = "0.0.0-dev";
      src = upstreamSrc;
      subPackages = [ "cmd" ];
      env.CGO_ENABLED = "0";
      ldflags = [
        "-s"
        "-w"
      ];
      # Run `nix-build nix -A manager` once; it will fail and print the real hash.
      vendorHash = "sha256-+zgHcA0d0EJ4Y7w5JbU7TySJ6Ce7YyrDMz3xJaVHG84=";
      postInstall = ''
        mv $out/bin/cmd $out/bin/manager
      '';
      meta.mainProgram = "manager";
    };

  # Build a layered OCI image for a given package set.
  buildImage =
    p: m:
    p.dockerTools.buildLayeredImage {
      name = "zot.rpcu.io/public/capi-janitor-openstack-go";
      tag = "latest";
      contents = [
        pkgs.cacert
        m
      ];
      config = {
        Entrypoint = [ "/bin/manager" ];
        ExposedPorts."8081/tcp" = { };
        User = "65532:65532";
        Labels = {
          "org.opencontainers.image.source" = "https://github.com/azimuth-cloud/capi-janitor-openstack-go";
          "org.opencontainers.image.licenses" = "Apache-2.0";
        };
      };
    };

  manager = buildManager pkgs;
  image = buildImage pkgs manager;

  # arm64 cross-compiled on an amd64 host.
  crossPkgs = pkgs.pkgsCross.aarch64-multiplatform;
  manager-arm64 = buildManager crossPkgs;
  image-arm64 = buildImage crossPkgs manager-arm64;

  # SBOM — reads Go build-info embedded in the static binary (survives -s -w).
  sbom =
    pkgs.runCommand "sbom.cdx.json"
      {
        nativeBuildInputs = [ pkgs.syft ];
      }
      ''
        export HOME=$TMPDIR
        syft scan ${manager}/bin/manager \
          --output cyclonedx-json=$out \
          --quiet
      '';
in
{
  inherit
    manager
    image
    image-arm64
    sbom
    ;
}
