# Repo rules that nix can check. A failing rule fails `checks.<system>.lint`,
# so `./scripts/verify.sh` (eval tier) and CI reject it with the message below.
{
  config,
  inputs,
  lib,
  options,
  self,
  ...
}:
let
  inherit (config.flake.modules) nixos;
  src = toString self;

  # Shared plumbing modules. Every other flake.modules.nixos.<name> is a
  # feature and needs docs/features/<name>.md or docs/features/<group>/<name>.md.
  plumbing = [
    "base"
    "users"
    "secrets"
    "disko"
    "server"
  ];

  readOr = path: if builtins.pathExists path then builtins.readFile path else null;
  trim = s: lib.strings.trim s;

  rel = f: builtins.unsafeDiscardStringContext (lib.removePrefix "${src}/" (toString f));

  # Which file defines each flake.modules.nixos.<name>.
  definitions = lib.concatMap (
    d:
    map (name: {
      inherit name;
      file = rel d.file;
    }) (lib.attrNames ((d.value.modules or { }).nixos or { }))
  ) options.flake.definitionsWithLocations;
  filesOf = name: lib.unique (map (d: d.file) (lib.filter (d: d.name == name) definitions));
  fileOf = name: lib.head (filesOf name);

  # ---- hosts ----

  hostErrors =
    name:
    let
      hostFile = "modules/hosts/${name}.nix";
      factsFile = "modules/hosts/_facts/${name}.nix";
      host = readOr "${src}/${hostFile}";
      facts = readOr "${src}/${factsFile}";
      # Options that nixos-generate-config writes. They belong in the facts file.
      hardwareOptions = [
        "hardware.cpu."
        "availableKernelModules"
        "boot.initrd.kernelModules"
        "boot.kernelModules"
        "boot.extraModulePackages"
        "enableRedistributableFirmware"
      ];
      handWritten = lib.filter (o: host != null && lib.hasInfix o host) hardwareOptions;
    in
    lib.optional (host == null) "hosts.${name} must be defined in ${hostFile}."
    ++ lib.optional (
      host != null && !(lib.hasInfix "./_facts/${name}.nix" host)
    ) "${hostFile} must import ./_facts/${name}.nix."
    ++ lib.optional (
      host != null && lib.hasInfix "modules.nixos.server" host
    ) "${hostFile} imports the server bundle, but modules/hosts.nix already adds it to every host."
    ++
      lib.optional (handWritten != [ ])
        "${hostFile} sets hardware facts (${toString handWritten}). nixos-anywhere --generate-hardware-config writes them to ${factsFile} at install time. Remove them from ${hostFile}."
    ++ lib.optional (
      facts == null
    ) "${factsFile} is missing. Before the install it contains exactly `{ }`."
    ++
      lib.optional
        (
          facts != null
          && !(builtins.elem (trim facts) [
            "{ }"
            "{}"
          ])
          && !(lib.hasInfix "nixos-generate-config" facts)
        )
        "${factsFile} holds hand-written settings. Hardware facts come only from nixos-anywhere --generate-hardware-config at install time; before that the file is exactly `{ }`. Put host settings in ${hostFile}.";

  # ---- one feature per file, named after the feature ----

  byFile = lib.mapAttrs (_: ds: lib.unique (map (d: d.name) ds)) (
    lib.groupBy (d: d.file) definitions
  );
  fileErrors =
    lib.concatLists (
      lib.mapAttrsToList (
        file: names:
        lib.optional (lib.length names > 1)
          "${file} defines ${
            toString (map (n: "modules.nixos.${n}") names)
          }. Put each feature in its own file."
      ) byFile
    )
    ++ lib.concatMap (
      name:
      let
        files = filesOf name;
      in
      lib.optional (
        lib.length files > 1
      ) "modules.nixos.${name} is defined in ${toString files}. Keep a feature in one file."
      ++ lib.optional (
        lib.length files == 1 && baseNameOf (lib.head files) != "${name}.nix"
      ) "${lib.head files} defines modules.nixos.${name}. Name the file ${name}.nix."
    ) (lib.attrNames nixos);

  # ---- feature docs ----

  # A system with the feature. It only supplies the module's arguments.
  # Nothing in it is built.
  systemWith =
    name:
    inputs.nixpkgs.lib.nixosSystem {
      modules = [
        nixos.secrets
        nixos.disko
        nixos.${name}
        {
          nixpkgs.hostPlatform = "x86_64-linux";
          system.stateVersion = "26.05";
          fileSystems."/" = {
            device = "/dev/null";
            fsType = "ext4";
          };
        }
      ];
    };

  # Every option path that the feature's own module sets, read from the
  # module's attribute structure. A value is evaluated only to see whether it
  # is an attribute set to descend into.
  leavesOf =
    name:
    let
      sys = systemWith name;
      args = sys._module.args // {
        inherit (sys) config options;
        inherit lib;
        modulesPath = "${inputs.nixpkgs}/nixos/modules";
      };
      call = m: if lib.isFunction m then m args else m;
      wrapperKeys = [
        "_file"
        "_class"
        "key"
        "imports"
      ];
      # Unwrap the flake-parts and deferredModule wrappers down to the module
      # the feature file wrote.
      unwrap =
        m:
        let
          v = call m;
        in
        if lib.isAttrs v && v ? imports && lib.all (k: builtins.elem k wrapperKeys) (lib.attrNames v) then
          lib.concatMap unwrap v.imports
        else
          [ v ];
      defsOf =
        v:
        if v ? config || v ? options then
          v.config or { }
        else
          removeAttrs v (
            wrapperKeys
            ++ [
              "options"
              "disabledModules"
              "meta"
            ]
          );
      plainSet = v: lib.isAttrs v && !(v ? _type) && !(v ? outPath) && v != { };
      walk =
        path: v:
        if lib.isAttrs v && v ? _type then
          if v._type == "if" || v._type == "override" || v._type == "order" then
            walk path v.content
          else if v._type == "merge" then
            lib.concatMap (walk path) v.contents
          else
            [ path ]
        else if plainSet v then
          lib.concatLists (lib.mapAttrsToList (n: walk (path ++ [ n ])) v)
        else
          [ path ];
    in
    lib.unique (
      lib.concatMap (m: map (lib.concatStringsSep ".") (walk [ ] (defsOf m))) (unwrap nixos.${name})
    );

  requiredHeadings = [
    "## Why"
    "## What the module sets"
    "## What the module does not set"
    "## What depends on"
    "## Common tasks"
  ];

  # Every dotted suffix of an option path with at least two components.
  suffixes =
    p:
    let
      parts = lib.splitString "." p;
      n = lib.length parts;
    in
    map (i: lib.concatStringsSep "." (lib.drop i parts)) (lib.range 0 (lib.max 0 (n - 2)));

  # Option names in the first column of the "What the module sets" table.
  tableOptions =
    page:
    let
      section = lib.head (
        lib.splitString "\n## " (lib.last (lib.splitString "## What the module sets" page))
      );
      rows = lib.filter (l: lib.hasPrefix "| `" l) (lib.splitString "\n" section);
    in
    map (
      l: lib.head (lib.splitString " " (lib.head (lib.splitString "`" (lib.removePrefix "| `" l))))
    ) rows;

  # Feature pages sit in docs/features/, or one group directory below it,
  # such as docs/features/hermes/. Paths are relative to docs/features/.
  featureDir = "${src}/docs/features";
  allPages =
    let
      walk =
        rel:
        let
          entries =
            if builtins.pathExists "${featureDir}/${rel}" then builtins.readDir "${featureDir}/${rel}" else { };
        in
        lib.concatLists (
          lib.mapAttrsToList (
            n: t:
            if t == "directory" then
              walk "${rel}${n}/"
            else if t == "regular" && lib.hasSuffix ".md" n && n != "README.md" then
              [ "${rel}${n}" ]
            else
              [ ]
          ) entries
        );
    in
    walk "";
  depthOf = p: lib.length (lib.splitString "/" p);
  featurePages = lib.filter (p: depthOf p <= 2) allPages;
  deepPages = lib.filter (p: depthOf p > 2) allPages;
  pageOf =
    name:
    lib.findFirst (p: p == "${name}.md" || lib.hasSuffix "/${name}.md" p) "${name}.md" featurePages;

  featureErrors =
    name:
    let
      relPage = pageOf name;
      pagePath = "docs/features/${relPage}";
      page = readOr "${src}/${pagePath}";
      index = readOr "${src}/docs/features/README.md";
      file = fileOf name;
      leaves = leavesOf name;
      documented = leaf: lib.any (s: lib.hasInfix s page) (suffixes leaf);
      named = opt: lib.any (l: l == opt || lib.hasSuffix ".${opt}" l) leaves;
    in
    if page == null then
      [
        "modules.nixos.${name} (${file}) has no page. Add ${pagePath} with the sections of docs/features/tailscale.md and a row in docs/features/README.md."
      ]
    else
      lib.optional (
        index == null || !(lib.hasInfix "[${relPage}](${relPage})" index)
      ) "docs/features/README.md has no row for [${relPage}](${relPage})."
      ++ lib.optional (!(lib.hasInfix file page)) "${pagePath} must name its module file, ${file}."
      ++ map (h: "${pagePath} is missing the heading \"${h}\".") (
        lib.filter (h: !(lib.hasInfix "\n${h}" page)) requiredHeadings
      )
      ++ map (
        l: "${pagePath} does not name `${l}`, which ${file} sets. List it under \"What the module sets\"."
      ) (lib.filter (l: !(documented l)) leaves)
      ++ map (
        o: "${pagePath} lists `${o}` under \"What the module sets\", but ${file} does not set it."
      ) (lib.filter (o: !(named o)) (tableOptions page));

  orphanPageErrors = map (
    p: "docs/features/${p} documents no module. Remove it, or name it after a modules.nixos feature."
  ) (lib.filter (p: !(nixos ? ${lib.removeSuffix ".md" (baseNameOf p)})) featurePages);

  deepPageErrors = map (
    p:
    "docs/features/${p} sits more than one directory below docs/features/. Move it up to docs/features/ or to one group directory."
  ) deepPages;

  duplicatePageErrors =
    let
      names = lib.unique (map baseNameOf featurePages);
      pagesNamed = n: lib.filter (p: baseNameOf p == n) featurePages;
    in
    map (
      n:
      "docs/features has more than one page named ${n}: ${lib.concatStringsSep ", " (pagesNamed n)}. Keep one."
    ) (lib.filter (n: lib.length (pagesNamed n) > 1) names);

  errors =
    lib.concatMap hostErrors (lib.attrNames config.hosts)
    ++ fileErrors
    ++ lib.concatMap featureErrors (lib.subtractLists plumbing (lib.attrNames nixos))
    ++ orphanPageErrors
    ++ deepPageErrors
    ++ duplicatePageErrors;
in
{
  perSystem =
    { pkgs, ... }:
    {
      checks.lint =
        if errors == [ ] then
          pkgs.runCommand "lint" { } "touch $out"
        else
          throw ("repo lint failed:\n" + lib.concatMapStrings (e: "  - ${e}\n") errors);
    };
}
