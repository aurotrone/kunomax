# nix/checks.nix — Build-time verification tests
#
# Checks are Linux-only: the full Python venv (via uv2nix) includes
# transitive deps like onnxruntime that lack compatible wheels on
# aarch64-darwin. The package and devShell still work on macOS.
{ inputs, ... }: {
  perSystem = { pkgs, lib, self', ... }:
    let
      kunomax-agent = self'.packages.default;
      kunomaxVenv = kunomax-agent.kunomaxVenv;

      configMergeScript = pkgs.callPackage ./configMergeScript.nix { };

      # Same lock-derived interpreter the packages use (nix/pythonLock.nix
      # owns the pm/lock.json -> family -> nixpkgs selection).
      pythonLock = pkgs.callPackage ./pythonLock.nix { };

      # ── How the checks evaluate the modules ───────────────────────────
      # The checks evaluate both modules for real. The NixOS module goes
      # through lib.evalModules with the NixOS module list. The Home Manager
      # module goes through the homeManagerConfiguration function of
      # home-manager. The option system rejects a wrong type, an option that
      # does not exist, and a broken activation string. Each of these faults
      # then stops the check, and not the rebuild of a user.
      evalNixosModule =
        settings:
        inputs.nixpkgs.lib.evalModules {
          modules = import "${inputs.nixpkgs}/nixos/modules/module-list.nix" ++ [
            inputs.self.nixosModules.default
            { _module.args.lib = inputs.nixpkgs.lib; }
            { nixpkgs.hostPlatform = pkgs.stdenv.hostPlatform.system; }
            {
              system.stateVersion = "24.11";
              boot.loader.grub.enable = false;
              fileSystems."/" = {
                device = "/dev/null";
                fsType = "ext4";
              };
            }
            { services.kunomax-agent = settings; }
          ];
        };

      evalHomeModule =
        settings:
        inputs.home-manager.lib.homeManagerConfiguration {
          inherit pkgs;
          modules = [
            inputs.self.homeManagerModules.default
            {
              home = {
                username = "kunomax-check";
                homeDirectory = "/home/kunomax-check";
                stateVersion = "24.11";
              };
            }
            { services.kunomax-agent = settings; }
          ];
        };

      # The programs./services. split means a check often needs both halves.
      # This takes each one as its own attribute set.
      evalHomeSplit =
        {
          programs ? { },
          services ? { },
        }:
        inputs.home-manager.lib.homeManagerConfiguration {
          inherit pkgs;
          modules = [
            inputs.self.homeManagerModules.default
            {
              home = {
                username = "kunomax-check";
                homeDirectory = "/home/kunomax-check";
                stateVersion = "24.11";
              };
            }
            {
              programs.kunomax-agent = programs;
              services.kunomax-agent = services;
            }
          ];
        };

      # The option names that each module defines under
      # services.kunomax-agent. The internal names that the module system adds
      # are not in the list.
      moduleOptionNames =
        eval: lib.attrNames (lib.filterAttrs (n: _: !lib.hasPrefix "_" n) eval.options.services.kunomax-agent);

      # These options belong to one module by design. The check does not
      # compare the two lists against each other, because that test only
      # detects a change. The important property is that each shared option
      # is on both modules.
      nixosOnlyOptions = [
        "addToSystemPackages"
        "container"
        "createUser"
        "group"
        "stateDir"
        "user"
      ];
      homeOnlyOptions = [
        "gateway"
        "kunomaxHome"
        "installPackage"
      ];

      # Auto-generated config key reference — always in sync with Python
      configKeys = pkgs.runCommand "kunomax-config-keys" {} ''
        set -euo pipefail
        export HOME=$TMPDIR
        ${kunomaxVenv}/bin/python3 -c '
import json, sys
from kunomax_cli.config import DEFAULT_CONFIG

def leaf_paths(d, prefix=""):
    paths = []
    for k, v in sorted(d.items()):
        path = f"{prefix}.{k}" if prefix else k
        if isinstance(v, dict) and v:
            paths.extend(leaf_paths(v, path))
        else:
            paths.append(path)
    return paths

json.dump(sorted(leaf_paths(DEFAULT_CONFIG)), sys.stdout, indent=2)
' > $out
      '';
    in {
      packages.configKeys = configKeys;

      checks = {
        # Cross-platform evaluation — catches "not supported for interpreter"
        # errors (e.g. sphinx dropping python311) without needing a darwin builder.
        # Evaluation is pure and instant; it doesn't build anything.
        cross-eval = let
          targetSystems = builtins.filter
            (s: inputs.self.packages ? ${s})
            [ "x86_64-linux" "aarch64-linux" "aarch64-darwin" "x86_64-darwin" ];
          tryEvalPkg = sys:
            let pkg = inputs.self.packages.${sys}.default;
            in builtins.tryEval (builtins.seq pkg.drvPath true);
          results = map (sys: { inherit sys; result = tryEvalPkg sys; }) targetSystems;
          failures = builtins.filter (r: !r.result.success) results;
          failMsg = lib.concatMapStringsSep "\n" (r: "  - ${r.sys}") failures;
        in pkgs.runCommand "kunomax-cross-eval" { } (
          if failures != [] then
            throw "Package fails to evaluate on:\n${failMsg}"
          else ''
            echo "PASS: package evaluates on all ${toString (builtins.length targetSystems)} platforms"
            mkdir -p $out
            echo "ok" > $out/result
          ''
        );

        # pm/lock.json pins provenance sidecars (checksums.txt, .sig/.asc)
        # next to these archives. `nix flake check` otherwise only evaluates
        # the pm derivations, so a sidecar leaking into srcs ("do not know
        # how to unpack") stayed green; build the sidecar-bearing pin.
        pm-packages-unpack = pkgs.runCommand "kunomax-pm-packages-unpack" { } ''
          test -x ${self'.packages.pm-iron-proxy}/iron-proxy
          mkdir -p $out
          echo "ok" > $out/result
        '';

        # The pm artifacts are upstream glibc binaries. autoPatchelf rewrites
        # their interpreter at build time, and this sandbox has no
        # /lib64/ld-linux-x86-64.so.2 (that is host nix-ld), so exec'ing them
        # here is the proof they run on a host that never enabled nix-ld.
        pm-packages-exec = pkgs.runCommand "kunomax-pm-packages-exec" { } ''
          mkdir -p $out
          if [ -e /lib64/ld-linux-x86-64.so.2 ]; then
            echo "sandbox unexpectedly carries a host loader; this proves nothing" >&2
            exit 1
          fi
          ${self'.packages.pm-uv}/bin/uv --version > $out/uv
          ${self'.packages.pm-node}/bin/node --version > $out/node
          ${self'.packages.pm-ffmpeg}/bin/ffmpeg -version > $out/ffmpeg
          ${self'.packages.pm-ripgrep}/bin/rg --version > $out/rg
          ${self'.packages.pm-python}/bin/python3 -c 'import ssl, sqlite3' > $out/python
          cat $out/*
        '';

        # The dev shell's KUNOMAX_PYTHON must carry its own dependencies: the
        # TUI and the test runner launch it with PYTHONPATH replaced or cleared.
        dev-venv-self-contained = pkgs.runCommand "kunomax-dev-venv-self-contained" { } ''
          venv=${kunomax-agent.devVenv}
          env -i "$venv/bin/python3" -c '
          import sys, ruamel.yaml, openai, httpx, pytest
          assert sys.prefix == "'"$venv"'", sys.prefix
          assert sys.base_prefix == "${kunomax-agent.pmPython}", sys.base_prefix
          '
          env -i "$venv/bin/pytest" --version
          # Native dev commands survive alongside the re-shebanged scripts.
          env -i "$venv/bin/ruff" --version
          env -i "$venv/bin/ty" --version
          mkdir -p $out
          echo ok > $out/result
        '';

        # Verify the default package builds successfully (cross-platform).
        # On Linux the runtime checks below already depend on the package,
        # but this ensures darwin builders also build it during flake check.
        build-package = pkgs.runCommand "kunomax-build-package" { } ''
          echo "PASS: package built at ${kunomax-agent}"
          mkdir -p $out
          echo "ok" > $out/result
        '';

        # Inspect the shipped assets: successful JS compilation alone does
        # not prove Vite copied the generated public files into the package.
        frontend-icons = pkgs.runCommand "kunomax-frontend-icons" {
          nativeBuildInputs = [ (pkgs.python3.withPackages (ps: [ ps.pillow ])) ];
        } ''
          python3 - <<'PY'
          from pathlib import Path
          from PIL import Image

          desktop = Path('${self'.packages.desktop}/share')
          dist = desktop / 'kunomax-desktop/dist'
          launcher = desktop / 'icons/hicolor/1024x1024/apps/kunomax.png'
          for path in [launcher, dist / 'apple-touch-icon.png',
                       dist / 'nous-girl.png', dist / 'nous-girl-dark.png',
                       Path('${self'.packages.web}/favicon.ico')]:
              with Image.open(path) as image:
                  image.load()
                  assert image.width > 0 and image.height > 0, path
          with Image.open(launcher) as image, Image.open(dist / 'apple-touch-icon.png') as window_icon:
              assert image.size == window_icon.size
              assert image.convert('RGBA').tobytes() == window_icon.convert('RGBA').tobytes()
          print('PASS: desktop and web ship decodable generated icons; launcher matches window icon')
          PY
          mkdir -p $out
        '';

        # Verify the devShell builds successfully (cross-platform).
        build-devshell = pkgs.runCommand "kunomax-build-devshell" { } ''
          echo "PASS: devShell built at ${self'.devShells.default}"
          mkdir -p $out
          echo "ok" > $out/result
        '';

        # ── The Home Manager module ──────────────────────────────────────
        # This check evaluates homeManagerModules.default through the real
        # module system of home-manager. It runs on each platform. The module
        # supports Linux, with systemd user units, and Darwin, with launchd
        # agents. Each host checks its own kind of process.
        home-manager-module =
          let
            enabled = evalHomeSplit {
              programs.enable = true;
              services = {
                enable = true;
                gateway.enable = true;
                backend.mode = "serve";
                settings.model.default = "test/model";
                environment.KUNOMAX_TEST = "1";
                environmentFiles = [ "/run/secrets/kunomax-env" ];
                kunomaxHomeFiles."SOUL.md" = "test soul";
                # documents needs an explicit workingDirectory. The check
                # workspace-files-need-a-directory below asserts that rule.
                workingDirectory = "/home/test-user/workspace";
                documents."AGENTS.md" = "test agents";
                mcpServers.demo = {
                  command = "echo";
                  args = [ "hi" ];
                };
              };
            };
            cfg = enabled.config;

            # The gateway and the backend are two processes with one
            # KUNOMAX_HOME.
            processes =
              if pkgs.stdenv.hostPlatform.isDarwin then
                lib.mapAttrs (_: agent: {
                  argv = agent.config.ProgramArguments;
                  env = agent.config.EnvironmentVariables;
                }) (lib.filterAttrs (n: _: lib.hasPrefix "kunomax" n) cfg.launchd.agents)
              else
                lib.mapAttrs (_: unit: {
                  argv = [ unit.Service.ExecStart ];
                  env = unit.Service.Environment;
                }) (lib.filterAttrs (n: _: lib.hasPrefix "kunomax" n) cfg.systemd.user.services);

            names = lib.attrNames processes;
            argvOf = name: lib.concatStringsSep " " (lib.flatten (processes.${name}.argv));
            # The systemd Environment is a list of "K=V" strings. The launchd
            # equivalent is an attribute set. Make both into one "K=V K=V"
            # string, so that the assertions below are the same on each host.
            envOf =
              name:
              let
                env = processes.${name}.env;
              in
              lib.concatStringsSep " " (
                if lib.isAttrs env then lib.mapAttrsToList (k: v: "${k}=${toString v}") env else env
              );

            activation = cfg.home.activation.kunomaxAgentSetup.data;

            failures =
              lib.optional (names != [
                "kunomax-agent"
                "kunomax-backend"
              ]) "expected kunomax-agent + kunomax-backend processes, got: ${toString names}"
              ++ lib.optional (
                !lib.hasInfix "bin/kunomax gateway" (argvOf "kunomax-agent")
              ) "gateway process does not run `kunomax gateway`: ${argvOf "kunomax-agent"}"
              ++ lib.optional (
                !lib.hasInfix "bin/kunomax serve" (argvOf "kunomax-backend")
              ) "backend process does not run `kunomax serve`: ${argvOf "kunomax-backend"}"
              ++ lib.optional (
                !lib.hasInfix "--no-open" (argvOf "kunomax-backend")
              ) "backend must pass --no-open so a service never opens a browser"
              ++ lib.optional (
                lib.any (n: !lib.hasInfix "/home/kunomax-check/.kunomax" (envOf n)) names
              ) "gateway and backend must share one KUNOMAX_HOME"
              ++ lib.optional (
                cfg.home.sessionVariables.KUNOMAX_HOME or null != "/home/kunomax-check/.kunomax"
              ) "programs.kunomax-agent.enable must export KUNOMAX_HOME for interactive shells"
              ++ lib.optional (
                !lib.hasInfix "kunomax-config-merge" activation
              ) "activation must deep-merge config.yaml, not overwrite it"
              ++ lib.optional (
                !lib.hasInfix "/home/kunomax-check/.kunomax/SOUL.md" activation
              ) "kunomaxHomeFiles must install into KUNOMAX_HOME"
              ++ lib.optional (
                !lib.hasInfix "/home/test-user/workspace/AGENTS.md" activation
              ) "documents must install into workingDirectory"
              # The CLI reads KUNOMAX_MANAGED to name the rebuild command when
              # it refuses to write the configuration. A Home Manager install
              # has no nixos-rebuild command. Thus it must not report NixOS.
              ++ lib.optional (
                !lib.any (n: lib.hasInfix "KUNOMAX_MANAGED=home-manager" (envOf n)) names
              ) "processes must report KUNOMAX_MANAGED=home-manager"
              ++ lib.optional (
                !lib.hasInfix "kunomax-managed" activation
              ) "activation must write a .managed marker naming the managing system";
          in
          pkgs.runCommand "kunomax-home-manager-module" { } (
            if failures != [ ] then
              throw "Home Manager module check failed:\n${lib.concatMapStringsSep "\n" (f: "  - ${f}") failures}"
            else
              ''
                echo "PASS: home-manager module evaluates (${toString (lib.length names)} processes)"
                mkdir -p $out
                echo "ok" > $out/result
              ''
          );

        # ── Workspace files need a chosen directory ──────────────────────
        # `documents` goes into workingDirectory. The default of that option
        # is bad, and it is different on each module, so the modules refuse
        # the two options together.
        #
        # Home Manager reads the assertions while it builds `config`. Thus a
        # refused case throws an error and does not return a list. tryEval
        # makes the error into data again.
        workspace-files-need-a-directory =
          let
            accepts =
              settings:
              let
                cfg = (evalHomeModule ({ enable = true; } // settings)).config;
                probe = builtins.tryEval (lib.all (a: a.assertion) cfg.assertions);
              in
              probe.success && probe.value;

            rejects = settings: !(accepts settings);

            # This directory has the same text as the default. A comparison
            # of values reads it as untouched, but a comparison of priorities
            # sees the definition. This row is the reason that the code tests
            # the priority.
            sameAsDefault = "/home/kunomax-check";

            cases = [
              {
                name = "documents without a directory is refused";
                ok = rejects { documents."AGENTS.md" = "x"; };
              }
              {
                name = "documents with a directory is accepted";
                ok = accepts {
                  documents."AGENTS.md" = "x";
                  workingDirectory = "/srv/workspace";
                };
              }
              {
                name = "a directory equal to the default still counts as chosen";
                ok = accepts {
                  documents."AGENTS.md" = "x";
                  workingDirectory = sameAsDefault;
                };
              }
              {
                name = "mkDefault counts as chosen";
                ok = accepts {
                  documents."AGENTS.md" = "x";
                  workingDirectory = lib.mkDefault "/srv/workspace";
                };
              }
              {
                name = "kunomaxHomeFiles needs no directory";
                ok = accepts { kunomaxHomeFiles."SOUL.md" = "x"; };
              }
              {
                name = "no files at all is accepted";
                ok = accepts { };
              }
            ];

            failed = lib.filter (c: !c.ok) cases;
          in
          pkgs.runCommand "kunomax-workspace-files-need-a-directory" { } (
            if failed != [ ] then
              throw "workspace-files rule failed:\n${
                lib.concatMapStringsSep "\n" (c: "  - ${c.name}") failed
              }"
            else
              ''
                ${lib.concatMapStringsSep "\n" (c: ''echo "PASS: ${c.name}"'') cases}
                mkdir -p $out
                echo "ok" > $out/result
              ''
          );

        # ── The desktop application shares one KUNOMAX_HOME ───────────────
        # `programs.enable` exports KUNOMAX_HOME with home.sessionVariables,
        # which reaches an interactive shell only. Home Manager writes that
        # file to etc/profile.d, and a launcher from the desktop menu reads
        # no shell profile. Thus the desktop application would open ~/.kunomax
        # while the services use the KUNOMAX_HOME of the module, and the user
        # would see an empty application with no sessions and no keys.
        #
        # The launcher must therefore carry the value itself. This check
        # reads the real wrapper text of the package that the module
        # installs, and not an option value.
        home-manager-desktop =
          let
            tokenFile = "/run/secrets/kunomax-desktop-token";

            enabled = evalHomeSplit {
              programs = {
                enable = true;
                desktop.enable = true;
              };
              services = {
                enable = true;
                kunomaxHome = "/home/kunomax-check/.kunomax-work";
                # An override on purpose. Without one the effective package
                # IS the default package, so a launcher that pinned the plain
                # default would look correct while it shipped a second
                # runtime to anyone who customises theirs. The group must be
                # one the default package does not already ship.
                extraDependencyGroups = [ "mistral" ];
                backend = {
                  mode = "serve";
                  port = 9231;
                  sessionTokenFile = tokenFile;
                };
              };
            };
            cfg = enabled.config;

            desktopPackages = builtins.filter (p: (p.pname or "") == "kunomax-desktop") cfg.home.packages;
            desktop = lib.head desktopPackages;
            wrapper = desktop.installPhase;

            # Read the value that each --set flag gives the launcher. The
            # quotes are not part of the test: escapeShellArg adds them only
            # when the value needs them, and a path with no special character
            # arrives bare.
            setValue =
              name:
              let
                m = builtins.match ".*--set ${name} ['\"]?([^'\"\n ]*)['\"]?.*" wrapper;
              in
              if m == null then null else lib.head m;

            # The agent package that the module installs, and the runtime
            # that the launcher pins. These must be the same store path: a
            # second Kunomax runtime beside the services is the fault that
            # `programs.enable` plus a plain desktop package would give.
            agentPackages = builtins.filter (p: (p.pname or "") == "kunomax-agent") cfg.home.packages;

            # The backend of the service, as the unit or the agent runs it.
            backendArgvList =
              if pkgs.stdenv.hostPlatform.isDarwin then
                cfg.launchd.agents.kunomax-backend.config.ProgramArguments
              else
                [ cfg.systemd.user.services.kunomax-backend.Service.ExecStart ];
            backendArgvText = lib.concatStringsSep " " (lib.flatten backendArgvList);
            backendScript =
              let
                # writeShellScript gives a store path. Read the real text, so
                # the check tests the script and not the option that made it.
                path = lib.head (lib.splitString " " (lib.head (lib.flatten backendArgvList)));
              in
              builtins.readFile path;
            # The unit text that carries the token's path: an Environment
            # list (systemd) or an EnvironmentVariables set (launchd).
            backendTokenText =
              # Same NAME=value shape on both platforms, so one assertion
              # covers each: systemd renders an Environment list (with the
              # value quoted), launchd an attribute set that holds the bare
              # value.
              if pkgs.stdenv.hostPlatform.isDarwin then
                "KUNOMAX_DASHBOARD_SESSION_TOKEN=file:"
                + (cfg.launchd.agents.kunomax-backend.config.EnvironmentVariables.KUNOMAX_DASHBOARD_SESSION_TOKEN
                  or "")
              else
                lib.concatStringsSep "\n" cfg.systemd.user.services.kunomax-backend.Service.Environment;

            failures =
              lib.optional (
                lib.length desktopPackages != 1
              ) "programs.desktop.enable must install exactly one kunomax-desktop package, got ${toString (lib.length desktopPackages)}"
              ++ lib.optional (
                setValue "KUNOMAX_HOME" != "/home/kunomax-check/.kunomax-work"
              ) "the launcher must carry KUNOMAX_HOME: a GUI launcher reads no shell profile, so home.sessionVariables never reaches it (got: ${toString (setValue "KUNOMAX_HOME")})"
              ++ lib.optional (
                setValue "KUNOMAX_MANAGED" != "home-manager"
              ) "the launcher must report KUNOMAX_MANAGED=home-manager while the services own the configuration (got: ${toString (setValue "KUNOMAX_MANAGED")})"
              ++ lib.optional (
                lib.length agentPackages == 1
                && setValue "KUNOMAX_DESKTOP_KUNOMAX" != "${lib.head agentPackages}/bin/kunomax"
              ) "the launcher must pin the agent package that programs.enable installs, and not a second runtime: ${toString (setValue "KUNOMAX_DESKTOP_KUNOMAX")}"

              # ── The application reaches the backend of the service ──────
              ++ lib.optional (
                setValue "KUNOMAX_DESKTOP_REMOTE_URL" != "http://127.0.0.1:9231"
              ) "the launcher must name the backend of the service, or the application starts a second one (got: ${toString (setValue "KUNOMAX_DESKTOP_REMOTE_URL")})"
              ++ lib.optional (
                !lib.hasInfix "KUNOMAX_DESKTOP_REMOTE_TOKEN" wrapper
              ) "the launcher must give a token with the URL: the desktop resolver throws when the URL is set alone"

              # ── The token never enters the Nix store ────────────────────
              # The desktop launcher reads the file at start time (--run, not
              # --set: a --set value writes the token into a store path that
              # all users can read). The backend unit instead carries the
              # token's PATH in its environment and kunomax reads the file
              # itself, so the store never sees the token either way.
              ++ lib.optional (
                !lib.hasInfix tokenFile wrapper || !lib.hasInfix "--run" wrapper
              ) "the launcher must read the token from ${tokenFile} at start time, with --run"
              ++ lib.optional (
                !lib.hasInfix "KUNOMAX_DASHBOARD_SESSION_TOKEN=" backendTokenText
                || !lib.hasInfix "file:${tokenFile}" backendTokenText
              ) "the backend unit must name the token file in its environment, or kunomax mints a token the application cannot know"
              # With no waitFor, a token must no longer force the launcher:
              # nothing in the command line has to read a secret any more.
              ++ lib.optional (
                lib.hasInfix "kunomax-backend-launch" backendArgvText
              ) "a sessionTokenFile alone must not force the launcher; the token path rides in the unit environment (got: ${backendArgvText})"

              # Secret managers leave a "$XDG_RUNTIME_DIR" placeholder in
              # secret paths for a shell to expand (agenix's Home Manager
              # module does). escapeShellArg freezes the placeholder into a
              # literal, so the desktop reader must expand it before its
              # readability check. The backend takes the path from the unit
              # environment verbatim, so nothing renders it through a shell.
              ++ lib.optional (
                !lib.hasInfix ''_token_file=''${_token_file//\$\{XDG_RUNTIME_DIR\}/''${XDG_RUNTIME_DIR:-}}'' wrapper
              ) "the desktop launcher must expand an unexpanded \"$XDG_RUNTIME_DIR\" in the token path"
              ++ lib.optional (
                setValue "KUNOMAX_DESKTOP_REMOTE_TOKEN" != null
              ) "the token must never be a --set value: makeWrapper writes it into the world-readable Nix store";
          in
          pkgs.runCommand "kunomax-home-manager-desktop" { } (
            if failures != [ ] then
              throw "Home Manager desktop check failed:\n${lib.concatMapStringsSep "\n" (f: "  - ${f}") failures}"
            else
              ''
                echo "PASS: the desktop launcher shares KUNOMAX_HOME, the runtime and the backend of the service"
                mkdir -p $out
                echo "ok" > $out/result
              ''
          );

        # ── The desktop application without the services ─────────────────
        # A person can want the application on a machine that runs no daemon.
        # Then nothing writes config.yaml or the .managed marker, so the
        # launcher must not claim a managed install: the CLI would refuse an
        # edit that nothing else owns. It must also not name a backend, since
        # there is none.
        home-manager-desktop-standalone =
          let
            enabled = evalHomeSplit {
              programs = {
                enable = true;
                desktop.enable = true;
              };
            };
            cfg = enabled.config;

            desktopPackages = builtins.filter (p: (p.pname or "") == "kunomax-desktop") cfg.home.packages;
            wrapper = (lib.head desktopPackages).installPhase;

            failures =
              lib.optional (
                lib.length desktopPackages != 1
              ) "programs.desktop.enable must install the application with no services enabled"
              ++ lib.optional (
                !lib.hasInfix "--set KUNOMAX_HOME" wrapper
              ) "the launcher must carry KUNOMAX_HOME even with no services"
              ++ lib.optional (
                lib.hasInfix "KUNOMAX_MANAGED" wrapper
              ) "the launcher must not claim a managed install when no activation writes one"
              ++ lib.optional (
                lib.hasInfix "KUNOMAX_DESKTOP_REMOTE_URL" wrapper
              ) "the launcher must not name a backend when the services run none"
              ++ lib.optional (
                cfg.systemd.user.services ? kunomax-backend || cfg.launchd.agents ? kunomax-backend
              ) "programs.enable alone must start no service";
          in
          pkgs.runCommand "kunomax-home-manager-desktop-standalone" { } (
            if failures != [ ] then
              throw "Home Manager standalone desktop check failed:\n${lib.concatMapStringsSep "\n" (f: "  - ${f}") failures}"
            else
              ''
                echo "PASS: the application runs with no services, and claims nothing that no activation wrote"
                mkdir -p $out
                echo "ok" > $out/result
              ''
          );

        # ── installPackage names its replacement ─────────────────────────
        # The option was removed by the programs./services. split. It
        # defaulted to true, so a person who never named it still got the
        # command line. A silent removal thus leaves them with no `kunomax`
        # and no message. The module must refuse the configuration and name
        # the replacement.
        home-manager-install-package-removed =
          let
            common = import ./moduleCommon.nix { inherit lib; };

            # `builtins.length` is enough to force the assertion, because
            # Home Manager wraps the whole `config` in its assertion check.
            # `lib.deepSeq` would walk each package of the closure instead,
            # and overflow the stack before it reached an answer.
            refuses =
              value:
              !(builtins.tryEval (
                builtins.length
                  (evalHomeSplit {
                    services = {
                      enable = true;
                      installPackage = value;
                    };
                  }).config.home.packages
              )).success;

            # The check calls the same function the module calls, so it reads
            # the real message. Matching the source text of the module instead
            # would pass while the message was wrong.
            messageFor = common.installPackageRemovedMessage;

            cases = [
              {
                value = true;
                expect = "programs.kunomax-agent.enable = true;";
              }
              {
                value = false;
                expect = "programs.kunomax-agent.enable = false;";
              }
            ];

            failures =
              lib.concatMap (
                case:
                lib.optional (
                  !refuses case.value
                ) "installPackage = ${lib.boolToString case.value} must be refused"
                ++ lib.optional (
                  !lib.hasInfix case.expect (messageFor case.value)
                ) "the message for installPackage = ${lib.boolToString case.value} must name `${case.expect}`"
                ++ lib.optional (
                  !lib.hasInfix "installPackage was removed" (messageFor case.value)
                ) "the message must say that the option was removed"
              ) cases
              ++ lib.optional (
                # A configuration that never names the option must still work.
                # An assertion that fires on the default value would break each
                # existing user at once.
                refuses null
              ) "a configuration that never names installPackage must evaluate";
          in
          pkgs.runCommand "kunomax-home-manager-install-package-removed" { } (
            if failures != [ ] then
              throw "installPackage removal check failed:\n${lib.concatMapStringsSep "\n" (f: "  - ${f}") failures}"
            else
              ''
                echo "PASS: installPackage is refused with guidance, and its absence evaluates"
                mkdir -p $out
                echo "ok" > $out/result
              ''
          );

        # ── The two modules keep the same options ────────────────────────
        # The modules share one option set, in nix/moduleCommon.nix. Thus a
        # NixOS example works on Home Manager without a change. This check
        # asserts that relation and not the current list of names. An option
        # that goes into the shared set must appear on both modules. An
        # option for one module must be in that module's exclusion list.
        module-option-parity =
          let
            nixosNames = moduleOptionNames (evalNixosModule { });
            homeNames = moduleOptionNames (evalHomeModule { });

            sharedFromNixos = lib.subtractLists nixosOnlyOptions nixosNames;
            sharedFromHome = lib.subtractLists homeOnlyOptions homeNames;

            missingInHome = lib.subtractLists homeNames sharedFromNixos;
            missingInNixos = lib.subtractLists nixosNames sharedFromHome;

            # These two values check the exclusion lists. An entry for an
            # option that does not exist makes the check weaker, and gives no
            # message.
            staleNixosOnly = lib.subtractLists nixosNames nixosOnlyOptions;
            staleHomeOnly = lib.subtractLists homeNames homeOnlyOptions;

            failures =
              lib.optional (
                missingInHome != [ ]
              ) "shared options missing from the Home Manager module: ${toString missingInHome} (add to nix/moduleCommon.nix, or list under nixosOnlyOptions if system-scoped)"
              ++ lib.optional (
                missingInNixos != [ ]
              ) "shared options missing from the NixOS module: ${toString missingInNixos} (add to nix/moduleCommon.nix, or list under homeOnlyOptions if user-scoped)"
              ++ lib.optional (
                staleNixosOnly != [ ]
              ) "nixosOnlyOptions names options the NixOS module no longer defines: ${toString staleNixosOnly}"
              ++ lib.optional (
                staleHomeOnly != [ ]
              ) "homeOnlyOptions names options the Home Manager module no longer defines: ${toString staleHomeOnly}";
          in
          pkgs.runCommand "kunomax-module-option-parity" { } (
            if failures != [ ] then
              throw "Module option parity failed:\n${lib.concatMapStringsSep "\n" (f: "  - ${f}") failures}"
            else
              ''
                echo "PASS: ${toString (lib.length sharedFromNixos)} shared options present on both modules"
                mkdir -p $out
                echo "ok" > $out/result
              ''
          );
      } // lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
        # ── The NixOS module ─────────────────────────────────────────────
        # This check runs on Linux only. The evaluation of a NixOS module
        # needs a Linux hostPlatform.
        workspace-activation-boundary =
          let
            common = import ./moduleCommon.nix { inherit lib; };
            state = "/var/lib/kunomax";
            evaluate = stateDir: workingDirectory: (evalNixosModule {
              enable = true;
              container.enable = true;
              inherit stateDir workingDirectory;
            }).config;
            check = stateDir: workingDirectory: external: cwd:
              let
                cfg = evaluate stateDir workingDirectory;
                script = cfg.system.activationScripts."kunomax-agent-setup".text;
                installs = lib.count (line: lib.hasInfix "install -d -o kunomax -g kunomax -m 2770 " line) (
                  lib.splitString "\n" script
                );
                # The generated config's store path includes its terminal.cwd setting.
                expected = common.mkConfigFiles {
                  inherit pkgs;
                  cfg = cfg.services.kunomax-agent;
                  workingDirectory = cwd;
                };
              in
              lib.optional (installs != (if external then 2 else 1)) "root installs: ${stateDir} -> ${workingDirectory}"
              ++ lib.optional (
                !lib.hasInfix (builtins.unsafeDiscardStringContext "${expected.generated}") script
              ) "terminal.cwd: ${workingDirectory} -> ${cwd}"
              ++ lib.optional (!lib.all (a: a.assertion) cfg.assertions) "rejected ${stateDir} -> ${workingDirectory}";
            reject = option: value:
              let
                cfg = if option == "stateDir" then evaluate value "${state}/workspace" else evaluate state value;
                matches = a: !a.assertion && lib.hasInfix "services.kunomax-agent.${option}" a.message
                  && lib.hasInfix value a.message;
              in
              lib.optional (!lib.any matches cfg.assertions) "missing assertion for ${option} = ${value}";
            failures =
              check state "${state}/workspace" false "/data/workspace"
              ++ check "${state}/" "${state}/workspace" false "/data/workspace"
              ++ check "${state}//" "${state}/workspace/" false "/data/workspace"
              ++ check state "/var//lib/kunomax//nested/workspace" false "/data/nested/workspace"
              ++ check state state false "/data"
              ++ check state "${state}2/workspace" true "${state}2/workspace"
              ++ reject "workingDirectory" "/var/lib/../lib/kunomax/workspace"
              ++ reject "stateDir" "/var/lib/../lib/kunomax"
              ++ reject "workingDirectory" "${state}/../kunomax2/workspace"
              ++ reject "workingDirectory" "/var//lib/./kunomax/workspace"
              ++ reject "stateDir" "//var/./lib/kunomax"
              ++ reject "workingDirectory" "relative/workspace"
              ++ reject "stateDir" "relative/state";
          in
          if failures != [ ] then
            throw "workspace boundary: ${lib.concatStringsSep ", " failures}"
          else
            pkgs.runCommand "kunomax-workspace-activation-boundary" { } "touch $out";

        nixos-module =
          let
            cfg = (evalNixosModule {
              enable = true;
              backend.mode = "dashboard";
              settings.model.default = "test/model";
              environmentFiles = [ "/run/secrets/kunomax-env" ];
              kunomaxHomeFiles."SOUL.md" = "test soul";
            }).config;

            units = lib.filterAttrs (n: _: lib.hasPrefix "kunomax" n) cfg.systemd.services;
            names = lib.attrNames units;
            execOf = name: units.${name}.serviceConfig.ExecStart;
            activation = cfg.system.activationScripts."kunomax-agent-setup".text;

            # Container mode installs a regular root:root copy of the routing
            # file under /etc, outside every container mount; without
            # container mode there is none.
            containerModeEtc =
              (evalNixosModule {
                enable = true;
                container.enable = true;
              }).config.environment.etc."kunomax/container-mode" or null;

            failures =
              lib.optional (names != [
                "kunomax-agent"
                "kunomax-backend"
              ]) "expected kunomax-agent + kunomax-backend units, got: ${toString names}"
              ++ lib.optional (
                !lib.hasInfix "bin/kunomax gateway" (execOf "kunomax-agent")
              ) "gateway unit does not run `kunomax gateway`: ${execOf "kunomax-agent"}"
              ++ lib.optional (
                !lib.hasInfix "bin/kunomax dashboard" (execOf "kunomax-backend")
              ) "backend unit does not run `kunomax dashboard`: ${execOf "kunomax-backend"}"
              ++ lib.optional (
                units.kunomax-agent.environment.KUNOMAX_HOME != units.kunomax-backend.environment.KUNOMAX_HOME
              ) "gateway and backend must share one KUNOMAX_HOME"
              ++ lib.optional (
                !lib.hasInfix "/var/lib/kunomax/.kunomax/SOUL.md" activation
              ) "kunomaxHomeFiles must install into KUNOMAX_HOME"
              ++ lib.optional (
                containerModeEtc == null
                || containerModeEtc.mode != "0644"
                || containerModeEtc.user != "+0"
                || !lib.hasInfix "container_name=kunomax-agent" containerModeEtc.text
                || !lib.hasInfix "\nkunomax_home=/var/lib/kunomax/.kunomax\n" containerModeEtc.text
              ) "container mode must install a 0644 root copy of the routing file, naming kunomax_home, at /etc/kunomax/container-mode"
              ++ lib.optional (
                cfg.environment.etc ? "kunomax/container-mode"
              ) "without container mode there must be no /etc/kunomax/container-mode";

            # You cannot use container mode and the backend together. The
            # module says so with an assertion. Without the assertion it
            # makes a unit that never starts.
            containerConflict = builtins.tryEval (
              lib.deepSeq
                (evalNixosModule {
                  enable = true;
                  container.enable = true;
                  backend.mode = "serve";
                }).config.system.build.toplevel.drvPath
                true
            );
          in
          pkgs.runCommand "kunomax-nixos-module" { } (
            if failures != [ ] then
              throw "NixOS module check failed:\n${lib.concatMapStringsSep "\n" (f: "  - ${f}") failures}"
            else if containerConflict.success then
              throw "NixOS module check failed:\n  - an assertion must reject backend.mode with container.enable"
            else
              ''
                echo "PASS: nixos module evaluates (${toString (lib.length names)} units)"
                mkdir -p $out
                echo "ok" > $out/result
              ''
          );

        # ── How the backend waits for its bind target ────────────────────
        # The backend binds to `host` immediately by default. A unit that
        # starts at boot can lose the race against the daemon that supplies
        # the address, such as tailscaled. `backend.waitFor` puts a poll in
        # front of the bind. This check proves three properties: the default
        # keeps the direct command line, each wait mode makes a launcher that
        # polls and then execs kunomax, and the assertions reject a
        # configuration that cannot work.
        backend-bind-wait =
          let
            execOf =
              settings:
              (evalNixosModule ({ enable = true; } // settings)).config.systemd.services.kunomax-backend.serviceConfig.ExecStart;

            direct = execOf { backend.mode = "serve"; };

            hostnameWait = execOf {
              backend = {
                mode = "serve";
                host = "host.example.ts.net";
                waitFor = "hostname";
              };
            };

            interfaceWait = execOf {
              backend = {
                mode = "dashboard";
                waitFor = "interface";
                interfaceName = "tailscale0";
                waitTimeout = 30;
              };
            };

            # The launcher is a store path. Read it to see what it runs.
            hostnameScript = builtins.readFile hostnameWait;
            interfaceScript = builtins.readFile interfaceWait;

            evalFails =
              settings:
              !(builtins.tryEval (
                lib.deepSeq
                  (evalNixosModule ({ enable = true; } // settings)).config.system.build.toplevel.drvPath
                  true
              )).success;

            failures =
              # The default must not change.
              lib.optional (!lib.hasInfix "bin/kunomax serve --host 127.0.0.1" direct)
                "without waitFor the backend must exec kunomax directly, got: ${direct}"
              ++ lib.optional (lib.hasInfix "kunomax-backend-launch" direct)
                "without waitFor the backend must not use the launcher"

              # The hostname mode polls the resolver, then binds the name.
              ++ lib.optional (!lib.hasInfix "kunomax-backend-launch" hostnameWait)
                "waitFor = hostname must run the launcher, got: ${hostnameWait}"
              ++ lib.optional (!lib.hasInfix "getent hosts" hostnameScript)
                "the hostname launcher must poll with getent"
              ++ lib.optional (!lib.hasInfix "host.example.ts.net" hostnameScript)
                "the hostname launcher must poll for backend.host"
              ++ lib.optional (!lib.hasInfix "exec " hostnameScript)
                "the launcher must exec kunomax, so that it keeps the MainPID"
              ++ lib.optional (!lib.hasInfix ''--host "$_target"'' hostnameScript)
                "the launcher must bind the address that the poll resolved"

              # The interface mode reads an address off the interface.
              ++ lib.optional (!lib.hasInfix "tailscale0" interfaceScript)
                "the interface launcher must poll backend.interfaceName"
              ++ lib.optional (!lib.hasInfix "_timeout=30" interfaceScript)
                "the launcher must use backend.waitTimeout"
              ++ lib.optional (!lib.hasInfix "bin/kunomax dashboard" interfaceScript)
                "the launcher must keep backend.mode"

              # The assertions reject what cannot work.
              ++
                lib.optional
                  (!evalFails {
                    backend = {
                      mode = "serve";
                      waitFor = "interface";
                    };
                  })
                  "an assertion must reject waitFor = interface without interfaceName"
              ++
                lib.optional
                  (!evalFails {
                    backend = {
                      mode = "serve";
                      interfaceName = "tailscale0";
                    };
                  })
                  "an assertion must reject interfaceName without waitFor = interface";
          in
          pkgs.runCommand "kunomax-backend-bind-wait" { } (
            if failures != [ ] then
              throw "backend bind wait check failed:\n${lib.concatMapStringsSep "\n" (f: "  - ${f}") failures}"
            else
              ''
                echo "PASS: backend bind wait (default, hostname, interface)"
                mkdir -p $out
                echo "ok" > $out/result
              ''
          );

        # ── The user manager that restart-safe cron workers need ─────────
        # The cron scheduler launches every job in a transient `systemd-run
        # --user --scope`, so that a gateway restart cannot kill a running job,
        # and it fails the fire closed when the scope cannot be created. A
        # system service has no user manager — and so no /run/user/<uid>/bus —
        # unless the uid lingers. That makes `linger` load-bearing for cron on
        # this module, not cosmetic: without it every job dies before an agent
        # starts. This check proves three properties: the uid the gateway runs
        # as lingers, a lingering gateway does not start before that uid's bus
        # exists, and a gateway whose uid does not linger waits for nothing.
        cron-worker-user-scope =
          let
            configOf = settings: (evalNixosModule ({ enable = true; } // settings)).config;

            managed = configOf { };
            gateway = managed.systemd.services.kunomax-agent;
            gatewayUser = gateway.serviceConfig.User;

            # The operator declares the user themselves. Nothing here knows
            # whether they lingered it, so nothing may assume a bus.
            unmanaged = (configOf { createUser = false; }).systemd.services.kunomax-agent;

            failures =
              lib.optional (!((managed.users.users.${gatewayUser}.linger or false) == true))
                "the uid the gateway runs as (${gatewayUser}) must linger: `systemd-run --user --scope` has no user manager to ask without it, and cron dispatch fails closed"
              ++ lib.optional (!lib.elem "linger-users.service" gateway.after)
                "a lingering gateway must be ordered after linger-users.service, the unit that runs `loginctl enable-linger`"
              ++ lib.optional (!lib.hasInfix "/run/user" gateway.preStart)
                "a lingering gateway must wait for its user bus before ExecStart: the bus environment is resolved once at startup, so a bus that appears later is one this process never sees"
              ++ lib.optional (lib.hasInfix "/run/user" unmanaged.preStart)
                "a gateway whose uid is not known to linger must not block on a user bus that may never arrive";
          in
          pkgs.runCommand "kunomax-cron-worker-user-scope" { } (
            if failures != [ ] then
              throw "cron worker user scope check failed:\n${lib.concatMapStringsSep "\n" (f: "  - ${f}") failures}"
            else
              ''
                echo "PASS: the gateway uid lingers and the unit waits for its user bus"
                mkdir -p $out
                echo "ok" > $out/result
              ''
          );

        # ── How .env is built ────────────────────────────────────────────
        # This check runs the real script that both modules use to build
        # $KUNOMAX_HOME/.env. The important property is that a second run
        # gives the same result. Activation runs at each rebuild. If the
        # script added the secrets to the file that exists, the file would
        # grow at each rebuild. The script writes the file again from the
        # base in the Nix store, which prevents that fault. This check proves
        # it.
        env-file-assembly =
          let
            envScript = (import ./moduleCommon.nix { inherit lib; }).mkEnvScript {
              inherit pkgs;
              environment = {
                KUNOMAX_PUBLIC = "visible";
              };
            };
          in
          pkgs.runCommand "kunomax-env-file-assembly" { } ''
            set -e
            workdir=$(mktemp -d)
            printf 'SECRET_TOKEN=s3cret\n' > "$workdir/secret-a"
            printf 'OTHER_TOKEN=t0ken\n' > "$workdir/secret-b"

            echo "=== First activation ==="
            ${envScript} "$workdir/.env" 0600 "$workdir/secret-a" "$workdir/secret-b"
            first=$(cat "$workdir/.env")

            grep -qx 'KUNOMAX_PUBLIC=visible' "$workdir/.env" || \
              (echo "FAIL: non-secret environment missing"; cat "$workdir/.env"; exit 1)
            grep -qx 'SECRET_TOKEN=s3cret' "$workdir/.env" || \
              (echo "FAIL: secret from environmentFile missing"; cat "$workdir/.env"; exit 1)
            grep -qx 'OTHER_TOKEN=t0ken' "$workdir/.env" || \
              (echo "FAIL: second environmentFile missing"; cat "$workdir/.env"; exit 1)
            echo "PASS: .env contains the declared environment and every secret"

            test "$(stat -c %a "$workdir/.env")" = "600" || \
              (echo "FAIL: .env mode is $(stat -c %a "$workdir/.env"), want 600"; exit 1)
            echo "PASS: .env installed with the requested mode"

            echo "=== Re-activation is idempotent ==="
            ${envScript} "$workdir/.env" 0600 "$workdir/secret-a" "$workdir/secret-b"
            second=$(cat "$workdir/.env")
            test "$first" = "$second" || \
              (echo "FAIL: second run changed .env"; diff <(echo "$first") <(echo "$second") || true; exit 1)

            COUNT=$(grep -c '^SECRET_TOKEN=' "$workdir/.env")
            test "$COUNT" -eq 1 || \
              (echo "FAIL: secret appears $COUNT times after two activations"; exit 1)
            echo "PASS: secrets are not accumulated across activations"

            echo "=== A removed environmentFile disappears ==="
            ${envScript} "$workdir/.env" 0600 "$workdir/secret-a"
            if grep -q '^OTHER_TOKEN=' "$workdir/.env"; then
              echo "FAIL: dropped environmentFile still present in .env"; exit 1
            fi
            echo "PASS: .env tracks the declared environmentFiles"

            mkdir -p $out
            echo "ok" > $out/result
          '';

        # ── Activation works below stateDir as the service user ──────────
        # The service user owns the tree below stateDir and can put a link
        # anywhere in it. Activation runs as root on each rebuild. This VM
        # check plants links as the service user, activates again, and proves
        # that the files the links name did not change, and that a root-only
        # environmentFile still reaches .env.
        #
        # The package is a stub: the check needs only the activation, and
        # the stub keeps the real package out of the VM closure.
        activation-as-service-user =
          let
            savePython = pkgs.python3.withPackages (ps: [ ps.ruamel-yaml ps.python-dotenv ps.pyyaml ps.requests ps.rich ]);
            stubVenv = pkgs.runCommand "kunomax-stub-venv" { } ''
              mkdir -p $out/bin $out/lib/kunomax_cli
              touch $out/lib/kunomax_cli/__init__.py
              echo 'DEFAULT_CONFIG = {"_config_version": 1}' > $out/lib/kunomax_cli/config_defaults.py
              printf '#!${pkgs.runtimeShell}\nPYTHONPATH=%s exec ${pkgs.python3}/bin/python3 "$@"\n' $out/lib > $out/bin/python3
              chmod +x $out/bin/python3
            '';
            stubPackage =
              (pkgs.writeShellScriptBin "kunomax" "exit 0").overrideAttrs (_: {
                passthru.kunomaxVenv = stubVenv;
              });
          in
          pkgs.testers.runNixOSTest {
            name = "kunomax-activation-as-service-user";
            nodes.machine =
              { lib, ... }:
              {
                imports = [ inputs.self.nixosModules.default ];
                users.users.localuser = {
                  isNormalUser = true;
                  extraGroups = [ "kunomax" ];
                };
                services.kunomax-agent = {
                  enable = true;
                  addToSystemPackages = true;
                  package = stubPackage;
                  settings.model.default = "test/model";
                  # env-later is missing until the last step of the test.
                  environmentFiles = [
                    "/run/kunomax-test/env"
                    "/run/kunomax-test/env-later"
                  ];
                  authFile = "/run/kunomax-test/auth.json";
                  workingDirectory = "/var/lib/kunomax/workspace";
                  documents."AGENTS.md" = "test document";
                  documents."notes/oncall.md" = "updated";
                  kunomaxHomeFiles."extra/docs.md" = "updated";
                };
                systemd.services.kunomax-agent.wantedBy = lib.mkForce [ ];
                # Named like the sops-nix snippet, so the module orders its
                # setup after it. Both secrets are readable by root only.
                system.activationScripts.setupSecrets.text = ''
                  mkdir -p /run/kunomax-test
                  printf 'TEST_TOKEN=tok-TEST\n' > /run/kunomax-test/env
                  printf '{"probe": "auth"}\n' > /run/kunomax-test/auth.json
                  chmod 0400 /run/kunomax-test/env /run/kunomax-test/auth.json
                '';
              };
            testScript = ''
              machine.wait_for_unit("multi-user.target")
              home = "/var/lib/kunomax/.kunomax"
              machine.succeed("/run/current-system/activate >&2")
              machine.succeed(f"grep -qx TEST_TOKEN=tok-TEST {home}/.env")
              machine.succeed(f"grep -q auth {home}/auth.json")
              # A group member saves through the same writer as /personality.
              machine.succeed(
                  f"runuser -u localuser -- env KUNOMAX_HOME={home} PYTHONPATH=${inputs.self} "
                  "${savePython}/bin/python3 -c 'from kunomax_cli.personality import persist_personality; "
                  "assert persist_personality(\"concise\")'"
              )
              machine.succeed(f"test $(stat -c %U:%G:%a {home}/config.yaml) = localuser:kunomax:660")
              machine.succeed("/run/current-system/activate >&2")
              machine.succeed(f"grep -q concise {home}/config.yaml && grep -q test/model {home}/config.yaml")

              # The global switch writes a whole document instead of a key.
              machine.succeed(
                  f"runuser -u localuser -- env KUNOMAX_HOME={home} PYTHONPATH=${inputs.self} "
                  "${savePython}/bin/python3 -c 'from kunomax_cli.model_switch import ModelSwitchResult, persist_model_selection; "
                  "persist_model_selection(ModelSwitchResult(success=True, new_model=\"test/other\", "
                  "target_provider=\"openrouter\", is_global=True))'"
              )
              machine.succeed(f"grep -q test/other {home}/config.yaml")
              machine.succeed(f"test $(stat -c %U:%G:%a {home}/config.yaml) = localuser:kunomax:660")
              machine.succeed("/run/current-system/activate >&2")
              machine.succeed(f"grep -q concise {home}/config.yaml && grep -q test/model {home}/config.yaml")

              # Older activations used root's install -D for nested documents.
              parents = ["/var/lib/kunomax/workspace/notes", f"{home}/extra"]
              for parent, name in zip(parents, ["oncall.md", "docs.md"]):
                  machine.succeed(f"chown root:kunomax {parent} && chmod 2755 {parent} && echo old > {parent}/{name}")
              machine.fail("/run/current-system/activate >&2")
              machine.succeed(f"grep -qx old {parents[0]}/oncall.md && grep -qx old {parents[1]}/docs.md")
              for parent in parents:
                  machine.succeed(
                      f"runuser -u kunomax -- sh -c 'mv {parent} {parent}.old && mkdir {parent} "
                      f"&& cp -R {parent}.old/. {parent}/'"
                  )
              machine.succeed("/run/current-system/activate >&2")
              machine.succeed(f"grep -qx updated {parents[0]}/oncall.md && grep -qx updated {parents[1]}/docs.md")

              machine.succeed(f"rm {home}/auth.json {home}/.env")
              machine.succeed("printf 'probe: original\\n' > /etc/kunomax-probe && chmod 0644 /etc/kunomax-probe")

              probe = "stat -c '%U:%G %a' /etc /etc/shadow /etc/kunomax-probe; cat /etc/kunomax-probe"
              before = machine.succeed(probe)
              machine.succeed(
                  "runuser -u kunomax -- sh -c '"
                  "mv /var/lib/kunomax/workspace /var/lib/kunomax/workspace.old"
                  " && ln -s /etc /var/lib/kunomax/workspace"
                  f" && ln -s /etc/shadow {home}/x.db"
                  f" && rm -f {home}/config.yaml && ln -s /etc/kunomax-probe {home}/config.yaml"
                  "'"
              )
              # A step that would reach through a link now fails as the
              # service user, so the activation may report an error here.
              print(machine.execute("/run/current-system/activate 2>&1")[1])
              after = machine.succeed(probe)
              assert before == after, f"activation changed files outside stateDir:\n{before}\n->\n{after}"
              machine.succeed("test ! -e /etc/AGENTS.md")

              machine.succeed(f"test -f {home}/config.yaml && ! test -L {home}/config.yaml")
              machine.succeed(f"grep -q test/model {home}/config.yaml")
              machine.succeed(f"grep -qx TEST_TOKEN=tok-TEST {home}/.env")
              machine.succeed(f"test \"$(stat -c '%U %a' {home}/.env)\" = 'kunomax 640'")
              machine.succeed(f"grep -q auth {home}/auth.json")
              machine.succeed(f"test \"$(stat -c '%U' {home}/config.yaml)\" = kunomax")

              # An environmentFile that fails to read keeps the old .env and
              # fails the activation.
              machine.succeed(
                  "runuser -u kunomax -- sh -c '"
                  "rm /var/lib/kunomax/workspace && mv /var/lib/kunomax/workspace.old /var/lib/kunomax/workspace"
                  "'"
              )
              machine.succeed("/run/current-system/activate >&2")
              env_before = machine.succeed(f"sha256sum {home}/.env")
              machine.succeed("mkdir /run/kunomax-test/env-later")
              machine.fail("/run/current-system/activate >&2")
              assert machine.succeed(f"sha256sum {home}/.env") == env_before, ".env changed after a failed read"
            '';
          };

        # ── The command lines of the services ────────────────────────────
        # The modules build these command lines. This check runs each one
        # through the real parser of the CLI. A subcommand or a flag with a
        # new name then fails here, and not as a service that restarts again
        # and again after a rebuild.
        #
        # The method: add one sentinel flag that the CLI does not know, and
        # parse without --help. argparse refuses unknown arguments before it
        # calls the command, so no process starts and no port is bound. The
        # error names each argument that argparse did not accept. If the
        # error names only the sentinel, the parser accepts each other flag.
        #
        # `--help` cannot do this job. It returns before argparse reads the
        # remainder of the command line.
        service-argv =
          let
            common = import ./moduleCommon.nix { inherit lib; };
            cfgFor = mode: {
              package = kunomax-agent;
              extraPythonPackages = [ ];
              extraDependencyGroups = [ ];
              extraArgs = [ ];
              backend = {
                inherit mode;
                host = "127.0.0.1";
                port = 9119;
                extraArgs = [ ];
                waitFor = null;
                interfaceName = null;
                waitTimeout = 120;
                # No token here: this case asserts the plain argv. The
                # withToken case below proves a token alone still yields the
                # same plain argv -- only a wait needs the launcher.
                sessionTokenFile = null;
              };
            };
            withToken =
              (cfgFor "serve")
              // {
                backend = (cfgFor "serve").backend // {
                  sessionTokenFile = "/run/secrets/kunomax-argv-probe-token";
                };
              };
            sentinel = "--kunomax-nix-argv-probe";
            probe = argv: lib.escapeShellArgs (argv ++ [ sentinel ]);
          in
          pkgs.runCommand "kunomax-service-argv" { } ''
            set -e
            export HOME=$(mktemp -d)

            check() {
              local label="$1"
              shift
              local output
              output=$("$@" 2>&1) && {
                echo "FAIL: $label — the sentinel flag was accepted, so this probe proves nothing"
                exit 1
              }
              case "$output" in
                *"unrecognized arguments: ${sentinel}")
                  echo "PASS: $label — every flag but the sentinel is recognized" ;;
                *"unrecognized arguments"*)
                  echo "FAIL: $label — the CLI also rejected flags the module passes:"
                  echo "$output" | tail -3
                  exit 1 ;;
                *)
                  echo "FAIL: $label — argv rejected before flag parsing (bad subcommand?):"
                  echo "$output" | tail -3
                  exit 1 ;;
              esac
            }

            check "gateway"   ${probe (common.gatewayArgv (cfgFor "none"))}
            check "serve"     ${probe (common.backendArgv { inherit pkgs; cfg = cfgFor "serve"; })}
            check "dashboard" ${probe (common.backendArgv { inherit pkgs; cfg = cfgFor "dashboard"; })}
            check "serve+token" ${probe (common.backendArgv { inherit pkgs; cfg = withToken; })}

            mkdir -p $out
            echo "ok" > $out/result
          '';

        # Verify binaries exist and are executable
        package-contents = pkgs.runCommand "kunomax-package-contents" { } ''
          set -e
          echo "=== Checking binaries ==="
          test -x ${kunomax-agent}/bin/kunomax || (echo "FAIL: kunomax binary missing"; exit 1)
          test -x ${kunomax-agent}/bin/kunomax-agent || (echo "FAIL: kunomax-agent binary missing"; exit 1)
          echo "PASS: All binaries present"

          ${kunomaxVenv}/bin/python3 -IB ${../scripts/ci/check_plugin_sdk_package.py} \
            ${kunomaxVenv}/${pythonLock.interpreter.sitePackages}

          echo "=== Checking version ==="
          ${kunomax-agent}/bin/kunomax --version 2>&1 | grep -qi "kunomax" || (echo "FAIL: version check"; exit 1)
          echo "PASS: Version check"

          echo "=== All checks passed ==="
          mkdir -p $out
          echo "ok" > $out/result
        '';

        # Exercise every declared command and the environment delivered by
        # makeWrapper, plus the shared assembler's store-reference contract.
        entry-points-sync = pkgs.runCommand "kunomax-entry-points-sync" { } ''
          ${kunomax-agent.python}/bin/python3 ${./tests/agent-references.py} \
            ${kunomax-agent} ${../pyproject.toml} ${kunomax-agent.agentInputsFile}
          mkdir -p $out
        '';

        # A pre-existing CLI install must not override the package's backend.
        desktop-backend = pkgs.runCommand "kunomax-desktop-backend" {
          nativeBuildInputs = [ kunomax-agent.python pkgs.cage ];
        } ''
          python3 ${./tests/desktop-backend.py} \
            ${self'.packages.desktop}/bin/kunomax-desktop ${kunomax-agent}/bin/kunomax
          mkdir -p $out
        '';

        # Verify CLI subcommands are accessible
        cli-commands = pkgs.runCommand "kunomax-cli-commands" { } ''
          set -e
          export HOME=$(mktemp -d)

          echo "=== Checking kunomax --help ==="
          ${kunomax-agent}/bin/kunomax --help 2>&1 | grep -q "gateway" || (echo "FAIL: gateway subcommand missing"; exit 1)
          ${kunomax-agent}/bin/kunomax --help 2>&1 | grep -q "config" || (echo "FAIL: config subcommand missing"; exit 1)
          echo "PASS: All subcommands accessible"

          echo "=== All CLI checks passed ==="
          mkdir -p $out
          echo "ok" > $out/result
        '';

        # Verify bundled skills are present in the package
        bundled-skills = pkgs.runCommand "kunomax-bundled-skills" { } ''
          set -e
          echo "=== Checking bundled skills ==="
          test -d ${kunomax-agent}/share/kunomax-agent/skills || (echo "FAIL: skills directory missing"; exit 1)
          echo "PASS: skills directory exists"

          # -L: skills/ is a symlink to the filtered source store path
          SKILL_COUNT=$(find -L ${kunomax-agent}/share/kunomax-agent/skills -name "SKILL.md" | wc -l)
          test "$SKILL_COUNT" -gt 0 || (echo "FAIL: no SKILL.md files found in skills directory"; exit 1)
          echo "PASS: $SKILL_COUNT bundled skills found"

          grep -q "KUNOMAX_BUNDLED_SKILLS" ${kunomax-agent}/bin/kunomax || \
            (echo "FAIL: KUNOMAX_BUNDLED_SKILLS not in wrapper"; exit 1)
          echo "PASS: KUNOMAX_BUNDLED_SKILLS set in wrapper"

          # Optional skills ship via the wrapper too (pythonSrc excludes
          # them from the wheel, so the env var is the only path in nix).
          test -d ${kunomax-agent}/share/kunomax-agent/optional-skills || \
            (echo "FAIL: optional-skills directory missing"; exit 1)
          OPT_COUNT=$(find -L ${kunomax-agent}/share/kunomax-agent/optional-skills -name "SKILL.md" | wc -l)
          test "$OPT_COUNT" -gt 0 || (echo "FAIL: no SKILL.md files in optional-skills"; exit 1)
          grep -q "KUNOMAX_OPTIONAL_SKILLS" ${kunomax-agent}/bin/kunomax || \
            (echo "FAIL: KUNOMAX_OPTIONAL_SKILLS not in wrapper"; exit 1)
          echo "PASS: $OPT_COUNT optional skills found, KUNOMAX_OPTIONAL_SKILLS set in wrapper"

          echo "=== All bundled skills checks passed ==="
          mkdir -p $out
          echo "ok" > $out/result
        '';

        # Verify bundled plugins (platforms, memory, context_engine) are present
        bundled-plugins = pkgs.runCommand "kunomax-bundled-plugins" { } ''
          set -e
          echo "=== Checking bundled plugins ==="
          test -d ${kunomax-agent}/share/kunomax-agent/plugins || (echo "FAIL: plugins directory missing"; exit 1)
          echo "PASS: plugins directory exists"

          test -f ${kunomax-agent}/share/kunomax-agent/plugins/platforms/irc/plugin.yaml || \
            (echo "FAIL: irc plugin manifest missing"; exit 1)
          echo "PASS: irc plugin manifest present"

          grep -q "KUNOMAX_BUNDLED_PLUGINS" ${kunomax-agent}/bin/kunomax || \
            (echo "FAIL: KUNOMAX_BUNDLED_PLUGINS not in wrapper"; exit 1)
          echo "PASS: KUNOMAX_BUNDLED_PLUGINS set in wrapper"

          echo "=== All bundled plugins checks passed ==="
          mkdir -p $out
          echo "ok" > $out/result
        '';

        # Verify bundled i18n locale catalogs are present and resolvable.
        # Regression for #23943 / #27632 / #35374 — sealed Nix venvs dropped
        # locales/, surfacing raw i18n keys like gateway.reset.header_default.
        bundled-locales = pkgs.runCommand "kunomax-bundled-locales" { } ''
          set -e
          echo "=== Checking bundled locales ==="
          test -d ${kunomax-agent}/share/kunomax-agent/locales || (echo "FAIL: locales directory missing"; exit 1)
          echo "PASS: locales directory exists"

          # -L: locales/ is a symlink to the source store path
          LOC_COUNT=$(find -L ${kunomax-agent}/share/kunomax-agent/locales -name "*.yaml" | wc -l)
          test "$LOC_COUNT" -ge 16 || (echo "FAIL: expected >=16 catalogs, found $LOC_COUNT"; exit 1)
          echo "PASS: $LOC_COUNT locale catalogs found"

          test -f ${kunomax-agent}/share/kunomax-agent/locales/en.yaml || (echo "FAIL: en.yaml missing"; exit 1)
          echo "PASS: en.yaml present"

          grep -q "KUNOMAX_BUNDLED_LOCALES" ${kunomax-agent}/bin/kunomax || \
            (echo "FAIL: KUNOMAX_BUNDLED_LOCALES not in wrapper"; exit 1)
          echo "PASS: KUNOMAX_BUNDLED_LOCALES set in wrapper"

          # locales/ is a bare data dir (no __init__.py), shipped via a
          # symlink + KUNOMAX_BUNDLED_LOCALES (not via wheel data-files).
          # Verify the wrapper override resolves real strings.
          export HOME=$(mktemp -d)
          RENDERED=$(cd "$HOME" && KUNOMAX_BUNDLED_LOCALES=${kunomax-agent}/share/kunomax-agent/locales \
            ${kunomaxVenv}/bin/python3 -c "from agent import i18n; print(i18n.t('gateway.reset.header_default', lang='en'))")
          echo "rendered: $RENDERED"
          test "$RENDERED" != "gateway.reset.header_default" || (echo "FAIL: i18n returned the raw key with KUNOMAX_BUNDLED_LOCALES set"; exit 1)
          echo "PASS: i18n renders a human string via the wrapper override"

          echo "=== All bundled locales checks passed ==="
          mkdir -p $out
          echo "ok" > $out/result
        '';

        # Verify bundled TUI is present and compiled
        bundled-tui = pkgs.runCommand "kunomax-bundled-tui" { } ''
          set -e
          echo "=== Checking bundled TUI ==="
          test -d ${kunomax-agent}/ui-tui || (echo "FAIL: ui-tui directory missing"; exit 1)
          echo "PASS: ui-tui directory exists"

          test -f ${kunomax-agent}/ui-tui/dist/entry.js || (echo "FAIL: compiled entry.js missing"; exit 1)
          echo "PASS: compiled entry.js present"

          # The compiled TUI runs these on KUNOMAX_PYTHON; the Python package lives in another
          # store path, so they must ship beside entry.js (#139208).
          for helper in gateway_bootstrap.py clipboard_image.py; do
            test -f ${kunomax-agent}/ui-tui/dist/scripts/$helper || \
              (echo "FAIL: TUI helper $helper missing"; exit 1)
          done
          echo "PASS: TUI Python helpers present"

          # self-contained bundle; no runtime node_modules expected

          grep -q "KUNOMAX_TUI_DIR" ${kunomax-agent}/bin/kunomax || \
            (echo "FAIL: KUNOMAX_TUI_DIR not in wrapper"; exit 1)
          echo "PASS: KUNOMAX_TUI_DIR set in wrapper"

          echo "=== All bundled TUI checks passed ==="
          mkdir -p $out
          echo "ok" > $out/result
        '';

        # Verify KUNOMAX_NODE is set in wrapper and points to Node 26+
        # (Kunomax pins its toolchain to Node 26 everywhere)
        kunomax-node = pkgs.runCommand "kunomax-node-version" { } ''
          set -e
          echo "=== Checking KUNOMAX_NODE in wrapper ==="
          grep -q "KUNOMAX_NODE" ${kunomax-agent}/bin/kunomax || \
            (echo "FAIL: KUNOMAX_NODE not set in wrapper"; exit 1)
          echo "PASS: KUNOMAX_NODE present in wrapper"

          KUNOMAX_NODE=$(sed -n "s/^export KUNOMAX_NODE='\(.*\)'/\1/p" ${kunomax-agent}/bin/kunomax)
          test -x "$KUNOMAX_NODE" || (echo "FAIL: KUNOMAX_NODE=$KUNOMAX_NODE not executable"; exit 1)
          echo "PASS: KUNOMAX_NODE executable at $KUNOMAX_NODE"

          NODE_MAJOR=$("$KUNOMAX_NODE" --version | sed 's/^v//' | cut -d. -f1)
          test "$NODE_MAJOR" -ge 26 || \
            (echo "FAIL: Node v$NODE_MAJOR < 26, Kunomax requires Node 26"; exit 1)
          echo "PASS: Node v$NODE_MAJOR >= 26"

          echo "=== All KUNOMAX_NODE checks passed ==="
          mkdir -p $out
          echo "ok" > $out/result
        '';

        # Verify KUNOMAX_MANAGED guard works on all mutation commands
        managed-guard = pkgs.runCommand "kunomax-managed-guard" { } ''
          set -e
          export HOME=$(mktemp -d)

          check_blocked() {
            local label="$1"
            shift
            OUTPUT=$(KUNOMAX_MANAGED=true "$@" 2>&1 || true)
            # Case-insensitive: the message names the managing system as the
            # identifier it is keyed by, and the display form is not the
            # property under test here.
            # A here-string, not `echo | grep -q`: grep exits at the first match, and an echo still
            # writing its second line then fails the pipeline under pipefail.
            grep -qi "managed by nixos" <<<"$OUTPUT" || (echo "FAIL: $label not guarded"; echo "$OUTPUT"; exit 1)
            echo "PASS: $label blocked in managed mode"
          }

          echo "=== Checking KUNOMAX_MANAGED guards ==="
          check_blocked "config set" ${kunomax-agent}/bin/kunomax config set model foo
          check_blocked "config edit" ${kunomax-agent}/bin/kunomax config edit

          echo "=== All guard checks passed ==="
          mkdir -p $out
          echo "ok" > $out/result
        '';

        # extraPythonPackages join the venv itself: importable with PYTHONPATH cleared (the TUI and
        # the test runner start Python that way), named in the stamp PM admits against, and never
        # carried by a wrapper PYTHONPATH.
        extra-python-packages = let
          # Built with the lock-derived interpreter, so this check fails
          # loudly if the package set and the lock drift apart.
          testPkg = pythonLock.interpreter.pkgs.pyfiglet;
          kunomaxWithExtra = kunomax-agent.override {
            extraPythonPackages = [ testPkg ];
          };
        in pkgs.runCommand "kunomax-extra-python-packages" { } ''
          set -e
          echo "=== Checking extraPythonPackages join the venv ==="

          env -u PYTHONPATH ${kunomaxWithExtra.kunomaxVenv}/bin/python3 -c 'import pyfiglet' || \
            (echo "FAIL: pyfiglet not importable from the venv without PYTHONPATH"; exit 1)
          echo "PASS: pyfiglet imports from the venv"

          if grep -q "PYTHONPATH" ${kunomaxWithExtra}/bin/kunomax; then
            echo "FAIL: the wrapper should not carry PYTHONPATH"; exit 1
          fi
          echo "PASS: wrapper carries no PYTHONPATH"

          ${kunomaxVenv}/bin/python3 -c '
          import json, sys
          stamp = json.load(open("${kunomaxWithExtra}/share/kunomax-agent/install-stamp.json"))
          assert stamp["pythonPath"] == ["${kunomaxWithExtra.kunomaxVenv}/${pythonLock.interpreter.sitePackages}"], stamp["pythonPath"]
          '
          echo "PASS: the stamp names the venv PM admits against"

          if env -u PYTHONPATH ${kunomaxVenv}/bin/python3 -c 'import pyfiglet' 2>/dev/null; then
            echo "FAIL: the base venv should not carry the extra"; exit 1
          fi
          echo "PASS: base package clean"

          echo "=== All extraPythonPackages checks passed ==="
          mkdir -p $out
          echo "ok" > $out/result
        '';

        # Extras ADD to what a package ships, through both entry points:
        # `pkgs.kunomax-agent.override { ... }` (the documented overlay path)
        # and the modules' extraPythonPackages / extraDependencyGroups.
        # Replacing semantics rebuilt the default package as `minimal` and
        # dropped every provider group. Each case asserts a positive effect
        # AND a preserved one, so an implementation that ignored the extras
        # fails too. Eval-only: a drvPath is the identity of what it builds.
        extras-extend-package = let
          testPkg = pythonLock.interpreter.pkgs.pyfiglet;
          # Not in the default package's groups, so adding it must show.
          newGroup = "mistral";
          path = drv: builtins.unsafeDiscardStringContext drv.drvPath;
          modulePackage = settings:
            (evalHomeModule ({ enable = true; } // settings)).config.programs.kunomax-agent.package;

          viaModulePlugin = modulePackage { extraPythonPackages = [ testPkg ]; };
          viaModuleGroup = modulePackage { extraDependencyGroups = [ newGroup ]; };
          viaModuleShipped = modulePackage { extraDependencyGroups = [ "anthropic" ]; };
          viaOverlayGroup = kunomax-agent.override { extraDependencyGroups = [ newGroup ]; };
          # No `or [ ]`: appending to prev.extraDependencyGroups is a shape users already write.
          viaFunctionGroup = kunomax-agent.override (prev: {
            extraDependencyGroups = prev.extraDependencyGroups ++ [ newGroup ];
          });
          viaOverlayShipped = kunomax-agent.override { extraDependencyGroups = [ "messaging" ]; };

          # A custom `package` that already carries extras of its own: the
          # module's extras must land on top of them, not replace them.
          testPkg2 = pythonLock.interpreter.pkgs.tabulate;
          newGroup2 = "ddgs";
          customPackage = kunomax-agent.override {
            extraDependencyGroups = [ newGroup ];
            extraPythonPackages = [ testPkg ];
          };
          viaModuleOnCustom = modulePackage {
            package = customPackage;
            extraDependencyGroups = [ newGroup2 ];
            extraPythonPackages = [ testPkg2 ];
          };
          bothExtras = kunomax-agent.override {
            extraDependencyGroups = [ newGroup newGroup2 ];
            extraPythonPackages = [ testPkg testPkg2 ];
          };

          cases = [
            {
              what = "module extraPythonPackages reaches the package";
              ok = path viaModulePlugin != path kunomax-agent;
            }
            {
              what = "module extraPythonPackages join the venv";
              ok = path viaModulePlugin.kunomaxVenv != path kunomaxVenv;
            }
            {
              what = "a new group changes the venv (not ignored)";
              ok = path viaFunctionGroup.kunomaxVenv != path kunomaxVenv;
            }
            {
              what = "module extraDependencyGroups == appending to the package's own";
              ok = path viaModuleGroup.kunomaxVenv == path viaFunctionGroup.kunomaxVenv;
            }
            {
              what = "overlay attrset override == appending (shipped groups survive)";
              ok = path viaOverlayGroup.kunomaxVenv == path viaFunctionGroup.kunomaxVenv;
            }
            {
              what = "module group the package already ships leaves the venv unchanged";
              ok = path viaModuleShipped.kunomaxVenv == path kunomaxVenv;
            }
            {
              what = "overlay group the package already ships leaves the venv unchanged";
              ok = path viaOverlayShipped.kunomaxVenv == path kunomaxVenv;
            }
            {
              what = "module extras on a custom package keep its groups (venv)";
              ok = path viaModuleOnCustom.kunomaxVenv == path bothExtras.kunomaxVenv;
            }
            {
              what = "module extras on a custom package keep its python packages";
              ok = path viaModuleOnCustom == path bothExtras;
            }
          ];
          report = lib.concatMapStrings (c: "${if c.ok then "PASS" else "FAIL"}: ${c.what}\n") cases;
        in pkgs.runCommand "kunomax-extras-extend-package" { inherit report; } ''
          echo "=== Checking extras extend the package's own ==="
          printf '%s' "$report"
          if printf '%s' "$report" | grep -q '^FAIL'; then exit 1; fi
          mkdir -p $out
          echo "ok" > $out/result
        '';

        # Exercise the actual uv2nix environment, not only the selector.
        python-lock-derived = pkgs.runCommand "kunomax-python-lock-derived" { } ''
          set -e
          echo "=== Checking Nix Python derives from pm/lock.json ==="
          family=${pythonLock.family}
          echo "locked family: $family"
          if [ "$family" != "$(${kunomaxVenv}/bin/python3 -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")')" ]; then
            echo "FAIL: selected interpreter major.minor does not match pm/lock.json"; exit 1
          fi
          echo "PASS: interpreter matches lock"
          mkdir -p $out
          echo "ok" > $out/result
        '';

        # Selection must reject a package set without the locked family.
        python-lock-no-fallback = let
          inherit (pythonLock) selectPython;
          lockedFamily = pythonLock.family;
          # Fake package sets as data: matching family -> selected; absent
          # family -> throw (never silently pick another interpreter).
          matching = { "python${builtins.replaceStrings [ "." ] [ "" ] lockedFamily}" = "fake-python-matching"; };
          missing = { };
          selected = selectPython lockedFamily matching;
          threw = !(builtins.tryEval (selectPython lockedFamily missing)).success;
        in pkgs.runCommand "kunomax-python-lock-no-fallback" { } ''
          set -e
          echo "=== Checking python selector has no silent fallback ==="
          if [ "${toString (selected == "fake-python-matching")}" != "1" ] || [ "${toString threw}" != "1" ]; then
            echo "FAIL: selector behavior wrong (selected=${toString selected} threw=${toString threw})"; exit 1
          fi
          echo "PASS: selector picks locked family, throws on missing family"
          mkdir -p $out
          echo "ok" > $out/result
        '';

        # Verify extraDependencyGroups passes through to python.nix
        extra-dependency-groups = let
          kunomaxWithGroups = kunomax-agent.override {
            extraDependencyGroups = [ "exa" ];
          };
        in pkgs.runCommand "kunomax-extra-dependency-groups" { } ''
          set -e
          echo "=== Checking extraDependencyGroups override evaluates ==="

          # Eval-only: verify the override produces valid derivation paths
          # without building the full venv (which is expensive and redundant
          # since the mechanism is just list concatenation into python.nix).
          echo "derivation: ${kunomaxWithGroups}"
          echo "venv: ${kunomaxWithGroups.kunomaxVenv}"
          echo "PASS: extraDependencyGroups override evaluates cleanly"

          echo "=== All extraDependencyGroups checks passed ==="
          mkdir -p $out
          echo "ok" > $out/result
        '';

        # Regression guard: messaging deps live outside [all], so the
        # #messaging variant must actually ship discord.py — otherwise
        # `nix profile install .#messaging` regresses to the broken default.
        messaging-variant = pkgs.runCommand "kunomax-messaging-variant" { } ''
          set -e
          echo "=== Checking discord.py importable from messaging variant ==="
          ${self'.packages.messaging.kunomaxVenv}/bin/python3 -c \
            "import discord; print(discord.__version__)"
          echo "PASS: discord.py importable from messaging variant venv"
          mkdir -p $out
          echo "ok" > $out/result
        '';

        # A fresh declarative install must be current to the Kunomax it ships
        # with. Kunomax cannot stamp config.yaml in managed mode, so an
        # unstamped file reads as version 0 and trips the support-floor
        # warning at every boot.
        generated-config-version =
          let
            common = import ./moduleCommon.nix { inherit lib; };
            configFiles = common.mkConfigFiles {
              inherit pkgs;
              cfg = {
                package = kunomax-agent;
                extraPythonPackages = [ ];
                extraDependencyGroups = [ ];
                configFile = null;
                settings.model.default = "test/nix-model";
              };
              workingDirectory = "/var/lib/kunomax/workspace";
            };
          in
          pkgs.runCommand "kunomax-generated-config-version" { } ''
            set -e
            export HOME=$(mktemp -d) KUNOMAX_HOME=$(mktemp -d)
            ${configMergeScript} ${configFiles.generated} "$KUNOMAX_HOME/config.yaml"
            ${kunomaxVenv}/bin/python3 -c '
            from kunomax_cli.config import check_config_version
            current, latest = check_config_version(raise_on_parse_error=True)
            assert current == latest, f"generated config.yaml reads as v{current}, package is v{latest}"
            print(f"PASS: generated config.yaml is at v{current}")
            '
            mkdir -p $out
            echo "ok" > $out/result
          '';

        # ── Config merge + round-trip test ────────────────────────────────
        # Tests the merge script (Nix activation behavior) across 8
        # scenarios, then verifies Python's load_config() reads correctly.
        config-roundtrip = let
          # Nix settings used across scenarios
          nixSettings = pkgs.writeText "nix-settings.json" (builtins.toJSON {
            model = "test/nix-model";
            toolsets = ["nix-toolset"];
            terminal = { backend = "docker"; timeout = 999; };
            mcp_servers = {
              nix-server = { command = "echo"; args = ["nix"]; };
            };
          });

          # Pre-built YAML fixtures for each scenario
          fixtureB = pkgs.writeText "fixture-b.yaml" ''
            model: "old-model"
            mcp_servers:
              old-server:
                url: "http://old"
          '';
          fixtureC = pkgs.writeText "fixture-c.yaml" ''
            skills:
              disabled:
                - skill-a
                - skill-b
            session_reset:
              mode: idle
              idle_minutes: 30
            streaming:
              enabled: true
            fallback_model:
              provider: openrouter
              model: test-fallback
          '';
          fixtureD = pkgs.writeText "fixture-d.yaml" ''
            model: "user-model"
            skills:
              disabled:
                - skill-x
            streaming:
              enabled: true
              transport: edit
          '';
          fixtureE = pkgs.writeText "fixture-e.yaml" ''
            mcp_servers:
              user-server:
                url: "http://user-mcp"
              nix-server:
                command: "old-cmd"
                args: ["old"]
          '';
          fixtureF = pkgs.writeText "fixture-f.yaml" ''
            terminal:
              cwd: "/user/path"
              custom_key: "preserved"
              env_passthrough:
                - USER_VAR
          '';

        in pkgs.runCommand "kunomax-config-roundtrip" {
          nativeBuildInputs = [ pkgs.jq ];
        } ''
          set -e
          export HOME=$(mktemp -d)
          ERRORS=""

          fail() { ERRORS="$ERRORS\nFAIL: $1"; }

          # Helper: run merge then load with Python, output merged JSON
          merge_and_load() {
            local kunomax_home="$1"
            export KUNOMAX_HOME="$kunomax_home"
            ${configMergeScript} ${nixSettings} "$kunomax_home/config.yaml"
            ${kunomaxVenv}/bin/python3 -c '
import json, sys
from kunomax_cli.config import load_config
json.dump(load_config(), sys.stdout, default=str)
'
          }

          # ═══════════════════════════════════════════════════════════════
          # Scenario A: Fresh install — no existing config.yaml
          # ═══════════════════════════════════════════════════════════════
          echo "=== Scenario A: Fresh install ==="
          A_HOME=$(mktemp -d)
          A_CONFIG=$(merge_and_load "$A_HOME")

          echo "$A_CONFIG" | jq -e '.model == "test/nix-model"' > /dev/null \
            || fail "A: model not set from Nix"
          echo "$A_CONFIG" | jq -e '.mcp_servers."nix-server".command == "echo"' > /dev/null \
            || fail "A: MCP nix-server missing"
          echo "PASS: Scenario A"

          # ═══════════════════════════════════════════════════════════════
          # Scenario B: Nix keys override existing values
          # ═══════════════════════════════════════════════════════════════
          echo "=== Scenario B: Nix overrides ==="
          B_HOME=$(mktemp -d)
          install -m 0644 ${fixtureB} "$B_HOME/config.yaml"
          B_CONFIG=$(merge_and_load "$B_HOME")

          echo "$B_CONFIG" | jq -e '.model == "test/nix-model"' > /dev/null \
            || fail "B: Nix model did not override"
          echo "PASS: Scenario B"

          # ═══════════════════════════════════════════════════════════════
          # Scenario C: User-only keys preserved
          # ═══════════════════════════════════════════════════════════════
          echo "=== Scenario C: User keys preserved ==="
          C_HOME=$(mktemp -d)
          install -m 0644 ${fixtureC} "$C_HOME/config.yaml"
          C_CONFIG=$(merge_and_load "$C_HOME")

          echo "$C_CONFIG" | jq -e '.skills.disabled == ["skill-a", "skill-b"]' > /dev/null \
            || fail "C: skills.disabled not preserved"
          echo "$C_CONFIG" | jq -e '.session_reset.mode == "idle"' > /dev/null \
            || fail "C: session_reset.mode not preserved"
          echo "$C_CONFIG" | jq -e '.session_reset.idle_minutes == 30' > /dev/null \
            || fail "C: session_reset.idle_minutes not preserved"
          echo "$C_CONFIG" | jq -e '.streaming.enabled == true' > /dev/null \
            || fail "C: streaming.enabled not preserved"
          echo "$C_CONFIG" | jq -e '.fallback_model.provider == "openrouter"' > /dev/null \
            || fail "C: fallback_model not preserved"
          echo "PASS: Scenario C"

          # ═══════════════════════════════════════════════════════════════
          # Scenario D: Mixed — Nix wins for its keys, user keys preserved
          # ═══════════════════════════════════════════════════════════════
          echo "=== Scenario D: Mixed merge ==="
          D_HOME=$(mktemp -d)
          install -m 0644 ${fixtureD} "$D_HOME/config.yaml"
          D_CONFIG=$(merge_and_load "$D_HOME")

          echo "$D_CONFIG" | jq -e '.model == "test/nix-model"' > /dev/null \
            || fail "D: Nix model did not override user model"
          echo "$D_CONFIG" | jq -e '.skills.disabled == ["skill-x"]' > /dev/null \
            || fail "D: user skills not preserved"
          echo "$D_CONFIG" | jq -e '.streaming.enabled == true' > /dev/null \
            || fail "D: user streaming not preserved"
          echo "PASS: Scenario D"

          # ═══════════════════════════════════════════════════════════════
          # Scenario E: MCP additive merge
          # ═══════════════════════════════════════════════════════════════
          echo "=== Scenario E: MCP additive merge ==="
          E_HOME=$(mktemp -d)
          install -m 0644 ${fixtureE} "$E_HOME/config.yaml"
          E_CONFIG=$(merge_and_load "$E_HOME")

          echo "$E_CONFIG" | jq -e '.mcp_servers."user-server".url == "http://user-mcp"' > /dev/null \
            || fail "E: user MCP server not preserved"
          echo "$E_CONFIG" | jq -e '.mcp_servers."nix-server".command == "echo"' > /dev/null \
            || fail "E: Nix MCP server did not override same-name user server"
          echo "$E_CONFIG" | jq -e '.mcp_servers."nix-server".args == ["nix"]' > /dev/null \
            || fail "E: Nix MCP server args wrong"
          echo "PASS: Scenario E"

          # ═══════════════════════════════════════════════════════════════
          # Scenario F: Nested deep merge
          # ═══════════════════════════════════════════════════════════════
          echo "=== Scenario F: Nested deep merge ==="
          F_HOME=$(mktemp -d)
          install -m 0644 ${fixtureF} "$F_HOME/config.yaml"
          F_CONFIG=$(merge_and_load "$F_HOME")

          echo "$F_CONFIG" | jq -e '.terminal.backend == "docker"' > /dev/null \
            || fail "F: Nix terminal.backend did not override"
          echo "$F_CONFIG" | jq -e '.terminal.timeout == 999' > /dev/null \
            || fail "F: Nix terminal.timeout did not override"
          echo "$F_CONFIG" | jq -e '.terminal.custom_key == "preserved"' > /dev/null \
            || fail "F: terminal.custom_key not preserved"
          echo "$F_CONFIG" | jq -e '.terminal.cwd == "/user/path"' > /dev/null \
            || fail "F: user terminal.cwd not preserved when Nix does not set it"
          echo "$F_CONFIG" | jq -e '.terminal.env_passthrough == ["USER_VAR"]' > /dev/null \
            || fail "F: user terminal.env_passthrough not preserved"
          echo "PASS: Scenario F"

          # ═══════════════════════════════════════════════════════════════
          # Scenario G: Idempotency — merging twice yields the same result
          # ═══════════════════════════════════════════════════════════════
          echo "=== Scenario G: Idempotency ==="
          G_HOME=$(mktemp -d)
          install -m 0644 ${fixtureD} "$G_HOME/config.yaml"
          ${configMergeScript} ${nixSettings} "$G_HOME/config.yaml"
          FIRST=$(cat "$G_HOME/config.yaml")
          ${configMergeScript} ${nixSettings} "$G_HOME/config.yaml"
          SECOND=$(cat "$G_HOME/config.yaml")

          if [ "$FIRST" != "$SECOND" ]; then
            fail "G: second merge produced different output"
            echo "--- first ---"
            echo "$FIRST"
            echo "--- second ---"
            echo "$SECOND"
          fi
          echo "PASS: Scenario G"

          # ═══════════════════════════════════════════════════════════════
          # Scenario H: A dump fault must leave the previous config intact
          # ═══════════════════════════════════════════════════════════════
          echo "=== Scenario H: Dump fault preservation ==="
          H_HOME=$(mktemp -d)
          install -m 0644 ${fixtureB} "$H_HOME/config.yaml"
          H_ORIG=$(cat "$H_HOME/config.yaml")
          MERGE_PY=$(head -n1 ${configMergeScript} | sed 's/^#!//')
          if "$MERGE_PY" -c '
import runpy, sys
import ruamel.yaml as ry
def _boom(self, data, stream=None, **kw):
    raise OSError("synthetic dump fault")
ry.YAML.dump = _boom
script = sys.argv[1]
sys.argv = ["kunomax-config-merge", sys.argv[2], sys.argv[3]]
runpy.run_path(script, run_name="__main__")
' "${configMergeScript}" "${nixSettings}" "$H_HOME/config.yaml" 2>/dev/null; then
            fail "H: synthetic dump fault did not fail the merge"
          fi
          if [ "$(cat "$H_HOME/config.yaml")" != "$H_ORIG" ]; then
            fail "H: config bytes changed after a failed merge"
          fi
          # find and not ls: under nullglob, a glob with no match is
          # dropped, and ls without arguments then succeeds.
          if [ -n "$(find "$H_HOME" -name 'config.yaml.*.tmp')" ]; then
            fail "H: temporary file left behind after a failed merge"
          fi
          echo "PASS: Scenario H"

          # ═══════════════════════════════════════════════════════════════
          # Report
          # ═══════════════════════════════════════════════════════════════
          if [ -n "$ERRORS" ]; then
            echo ""
            echo "FAILURES:"
            echo -e "$ERRORS"
            exit 1
          fi

          echo ""
          echo "=== All 8 merge scenarios passed ==="
          mkdir -p $out
          echo "ok" > $out/result
        '';
      };
    };
}
