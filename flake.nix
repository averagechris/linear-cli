{
  description = "Nix flake for linear";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    fleet.url = "github:averagechris/fleet/57f61be30619a89c932f7b0aeb80214b91c690d0";
  };

  outputs = {
    self,
    nixpkgs,
    flake-utils,
    fleet,
  }:
    flake-utils.lib.eachDefaultSystem (
      system: let
        pkgs = import nixpkgs {inherit system;};
        lib = pkgs.lib;
        cargoToml = fromTOML (builtins.readFile ./Cargo.toml);
        cliConfig = fromTOML (builtins.readFile ./config/cli.toml);
        package = cargoToml.package;
        cliProgram = cliConfig.cli.program_name;
        commonRustArgs = {
          # Build the locked AWS-LC sources; no system AWS-LC is supplied.
          dontCargoUseSystemLibs = true;
          version = package.version;
          src = lib.cleanSource ./.;

          cargoLock = {
            lockFile = ./Cargo.lock;
          };

          nativeBuildInputs = with pkgs; [
            pkg-config
          ];

          buildInputs = lib.optionals pkgs.stdenv.hostPlatform.isLinux (with pkgs; [
            openssl
          ]);
        };
        fetchUpstreamScript = ''
          # Refresh GitHub upstream refs in both git and jj. For jj, Git's
          # refs/remotes/upstream/master is exposed as the remote bookmark master@upstream.
          exec jj git fetch --remote upstream "$@"
        '';
        linkOpencodeSkillsScript = ''
          usage() {
            printf 'Usage: %s [--global | --project]\n\n' "$0"
            printf '  --project  Symlink skills into .opencode/skills/ in the repo root (default)\n'
            printf '  --global   Symlink skills into ~/.config/opencode/skills/\n'
          }

          mode="project"
          while [[ $# -gt 0 ]]; do
            case "$1" in
              --global)  mode="global"; shift ;;
              --project) mode="project"; shift ;;
              -h|--help) usage; exit 0 ;;
              *) printf 'Unknown argument: %s\n' "$1" >&2; usage >&2; exit 1 ;;
            esac
          done

          find_repo_root() {
            local dir
            dir="''${PWD}"

            while [[ "''${dir}" != "/" ]]; do
              if [[ -d "''${dir}/skills" && -f "''${dir}/flake.nix" ]]; then
                printf '%s\n' "''${dir}"
                return 0
              fi

              dir="$(dirname "''${dir}")"
            done

            printf 'Could not locate repository root from %s\n' "''${PWD}" >&2
            return 1
          }

          repo_root="$(find_repo_root)"
          source_dir="''${repo_root}/skills"

          if [[ "''${mode}" == "global" ]]; then
            target_dir="''${XDG_CONFIG_HOME:-''${HOME}/.config}/opencode/skills"
          else
            target_dir="''${repo_root}/.opencode/skills"
          fi

          mkdir -p "''${target_dir}"

          shopt -s nullglob
          linked=0
          for skill_dir in "''${source_dir}"/*; do
            [[ -d "''${skill_dir}" && -f "''${skill_dir}/SKILL.md" ]] || continue

            skill_name="$(basename "''${skill_dir}")"
            target_path="''${target_dir}/''${skill_name}"

            if [[ -L "''${target_path}" ]]; then
              rm "''${target_path}"
            elif [[ -e "''${target_path}" ]]; then
              printf 'Skipping existing non-symlink path: %s\n' "''${target_path}" >&2
              continue
            fi

            ln -s "''${skill_dir}" "''${target_path}"
            linked=$((linked + 1))
          done

          printf 'Linked %d skills into %s\n' "''${linked}" "''${target_dir}"
        '';
        ciSkillsRenderScript = ''
          exec bash ./scripts/render-skills.sh --check "$@"
        '';
        mkRepoScript = {
          name,
          runtimeInputs ? [],
          text,
        }:
          pkgs.writeShellApplication {
            inherit name runtimeInputs;
            inherit text;
          };
        linear = pkgs.rustPlatform.buildRustPackage (commonRustArgs
          // {
            pname = cliProgram;
            doCheck = false;
            postInstall = ''
              if [[ ! -e "$out/bin/${cliProgram}" ]]; then
                mv "$out/bin/${package.name}" "$out/bin/${cliProgram}"
              fi
              ln -s "${cliProgram}" "$out/bin/${package.name}"
            '';

            meta = lib.attrsets.filterAttrs (_: value: value != null) {
              description = package.description or null;
              homepage = package.homepage or package.repository or null;
              license =
                if (package.license or null) == "MIT"
                then lib.licenses.mit
                else null;
              mainProgram = cliProgram;
            };
          });
        fleetApps = fleet.lib.fleet.presets.rust {
          inherit pkgs self;
          pname = "linear-cli";
          binaries = ["linear"];
          subdir = "linear-cli";
          releaseBackend = "github";
          versionMode = "package";
          versionFile = "Cargo.toml";
          lockPackages = ["linear-cli"];
          releaseValidationApps = ["ci-skills-render"];
          ciExtraInputs = lib.optionals pkgs.stdenv.hostPlatform.isLinux [
            (pkgs.writeShellApplication {
              name = "pkg-config";
              text = ''
                export PKG_CONFIG_PATH="${pkgs.openssl.dev}/lib/pkgconfig''${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
                exec ${pkgs.pkg-config}/bin/pkg-config "$@"
              '';
            })
          ];
        };
        fleetAppPackage = name:
          pkgs.writeShellApplication {
            inherit name;
            text = ''
              exec ${fleetApps.apps.${name}.program} "$@"
            '';
          };
        ci-fmt = fleetAppPackage "ci-fmt";
        ci-clippy = fleetAppPackage "ci-clippy";
        ci-test = fleetAppPackage "ci-test";
        static-checks = fleetAppPackage "static-checks";
        prepare-release = fleetAppPackage "prepare-release";
        release-tag = fleetAppPackage "release-tag";
        release = fleetAppPackage "release";
        releaseArtifact = fleetApps.releaseArtifact system;
        homebrewArtifactPlatform =
          if pkgs.stdenv.hostPlatform.isDarwin && pkgs.stdenv.hostPlatform.isAarch64
          then "darwin-arm64"
          else if pkgs.stdenv.hostPlatform.isDarwin && pkgs.stdenv.hostPlatform.isx86_64
          then "darwin-amd64"
          else null;
        homebrewArtifactName =
          if homebrewArtifactPlatform == null
          then null
          else "linear-cli-v${package.version}-${homebrewArtifactPlatform}.tar.gz";
        homebrewArtifact =
          if homebrewArtifactName == null
          then null
          else
            pkgs.runCommand "linear-cli-homebrew-artifact-${package.version}" {
              nativeBuildInputs = with pkgs; [
                coreutils
                gnutar
                gzip
              ];
            } ''
              mkdir -p "$out" "$TMPDIR/stage"
              cp -p ${linear}/bin/${cliProgram} "$TMPDIR/stage/${cliProgram}"
              chmod 0555 "$TMPDIR/stage/${cliProgram}"

              tar \
                --sort=name \
                --format=ustar \
                --mtime='@1' \
                --owner=0 \
                --group=0 \
                --numeric-owner \
                -C "$TMPDIR/stage" \
                -cf - \
                ${cliProgram} | gzip -n > "$out/${homebrewArtifactName}"

              sha="$(sha256sum "$out/${homebrewArtifactName}" | cut -d ' ' -f1)"
              printf '%s  %s\n' "$sha" "${homebrewArtifactName}" > "$out/${homebrewArtifactName}.sha256"
            '';
        linear-runtime-tools = with pkgs;
          [
            git
            gh
            jujutsu
            less
          ]
          ++ lib.optionals stdenv.hostPlatform.isLinux [xdg-utils];
        linear-bundled = pkgs.symlinkJoin {
          name = "${cliProgram}-bundled-${package.version}";
          paths = [linear];
          nativeBuildInputs = [pkgs.makeWrapper];
          postBuild = ''
            wrapProgram "$out/bin/${cliProgram}" \
              --prefix PATH : ${lib.makeBinPath linear-runtime-tools}
          '';
        };
        fetch-upstream = mkRepoScript {
          name = "fetch-upstream";
          text = fetchUpstreamScript;
          runtimeInputs = with pkgs; [
            jujutsu
          ];
        };
        link-opencode-skills = mkRepoScript {
          name = "link-opencode-skills";
          text = linkOpencodeSkillsScript;
          runtimeInputs = with pkgs; [
            coreutils
          ];
        };
        ci-skills-render = mkRepoScript {
          name = "ci-skills-render";
          text = ciSkillsRenderScript;
          runtimeInputs = with pkgs; [
            bash
            coreutils
            diffutils
            findutils
            gnused
          ];
        };
        repo-scripts = pkgs.symlinkJoin {
          name = "${package.name}-scripts";
          paths = [
            ci-clippy
            ci-fmt
            ci-skills-render
            ci-test
            fetch-upstream
            link-opencode-skills
            prepare-release
            release
            release-tag
            static-checks
          ];
        };
        test-check = pkgs.rustPlatform.buildRustPackage (commonRustArgs
          // {
            pname = "${package.name}-tests";
            doCheck = true;
            installPhase = ''
              mkdir -p "$out"
            '';
          });
        fmt-check =
          pkgs.runCommand "${package.name}-fmt-check" {
            nativeBuildInputs = [ci-fmt];
            src = lib.cleanSource ./.;
          } ''
            export HOME="$TMPDIR"
            cp -R "$src" source
            chmod -R +w source
            cd source
            ci-fmt
            mkdir -p "$out"
          '';
        skills-check =
          pkgs.runCommand "${package.name}-skills-check" {
            nativeBuildInputs = [ci-skills-render];
            src = lib.cleanSource ./.;
          } ''
            export HOME="$TMPDIR"
            cp -R "$src" source
            chmod -R +w source
            cd source
            ci-skills-render
            mkdir -p "$out"
          '';
        release-contract-check =
          pkgs.runCommand "${package.name}-release-contract-check" {
            nativeBuildInputs = [release];
            src = lib.cleanSource ./.;
          } ''
            release --help > help.txt
            cat > expected-help.txt <<'EOF'
            usage: release --version X.Y.Z [--check] [--allow-downgrade]
              --check  nonmutating ref/version preflight only; does not run validation or build artifacts
            EOF
            diff -u expected-help.txt help.txt
            grep -Fq 'nix run .#release -- --version X.Y.Z --check' "$src/docs/release.md"
            grep -Fq 'nix run .#release -- --version X.Y.Z' "$src/docs/release.md"
            grep -Fq 'atomically pushes' "$src/docs/release.md"
            grep -Fq 'empty jj working-copy commit' "$src/docs/release.md"
            grep -Fq 'gh release create vX.Y.Z' "$src/docs/release.md"
            grep -Fq 'project=linear-cli' "$src/docs/release.md"
            workflow="$src/.github/workflows/release.yml"
            grep -Fq 'permissions: {}' "$workflow"
            grep -Fq '[[ "$GITHUB_REPOSITORY" == "averagechris/linear-cli" ]]' "$workflow"
            grep -Fq '^v[0-9]+\.[0-9]+\.[0-9]+$' "$workflow"
            grep -Fq 'git fetch --force --no-tags origin "refs/tags/$REQUESTED_TAG:refs/tags/$REQUESTED_TAG"' "$workflow"
            grep -Fq 'git cat-file -t "$REQUESTED_TAG"' "$workflow"
            grep -Fq 'git rev-parse "$REQUESTED_TAG^{tag}"' "$workflow"
            grep -Fq 'git rev-parse "$REQUESTED_TAG^{commit}"' "$workflow"
            grep -Fq '[[ "$GITHUB_SHA" == "$commit" ]]' "$workflow"
            grep -Fq '"$GITHUB_REF" == refs/heads/main' "$workflow"
            grep -Fq 'git merge-base --is-ancestor "$commit" "$GITHUB_SHA"' "$workflow"
            test "$(grep -Fc 'uses: averagechris/fleet/.github/workflows/release.yml@57f61be30619a89c932f7b0aeb80214b91c690d0' "$workflow")" -eq 2
            test "$(grep -Fc 'tag: ''${{ needs.validate.outputs.tag }}' "$workflow")" -eq 2
            test "$(grep -Fc 'platforms:' "$workflow")" -eq 2
            ! grep -Eq 'pull_request|secrets:|publish_release|pages|release create|release upload' "$workflow"
            mkdir -p "$out"
          '';
        # `nix fmt` invokes the formatter app without path arguments. Alejandra
        # treats no arguments as "format stdin", which fails on empty stdin, so
        # keep the formatter as Alejandra but default it to formatting the repo.
        nix-formatter = pkgs.writeShellApplication {
          name = "alejandra";
          runtimeInputs = with pkgs; [
            alejandra
          ];
          text = ''
            if [[ $# -eq 0 ]]; then
              exec alejandra .
            fi

            exec alejandra "$@"
          '';
        };
      in {
        formatter = nix-formatter;

        packages =
          {
            default = linear;
            ci-clippy = ci-clippy;
            ci-fmt = ci-fmt;
            ci-skills-render = ci-skills-render;
            ci-test = ci-test;
            linear-bundled = linear-bundled;
            linear = linear;
            linear-cli-bundled = linear-bundled;
            linear-cli = linear;
            fetch-upstream = fetch-upstream;
            link-opencode-skills = link-opencode-skills;
            prepare-release = prepare-release;
            release = release;
            release-tag = release-tag;
            scripts = repo-scripts;
            static-checks = static-checks;
          }
          // lib.optionalAttrs (homebrewArtifact != null) {
            "homebrew-artifact" = homebrewArtifact;
          }
          // lib.optionalAttrs (releaseArtifact != null) {
            "release-artifact" = releaseArtifact;
          };

        apps.default = flake-utils.lib.mkApp {
          drv = linear;
          exePath = "/bin/${cliProgram}";
        };
        apps.linear-bundled = flake-utils.lib.mkApp {
          drv = linear-bundled;
          exePath = "/bin/${cliProgram}";
        };
        apps.linear = flake-utils.lib.mkApp {
          drv = linear;
          exePath = "/bin/${cliProgram}";
        };
        apps.linear-cli = flake-utils.lib.mkApp {
          drv = linear;
          exePath = "/bin/${cliProgram}";
        };
        apps.linear-cli-bundled = flake-utils.lib.mkApp {
          drv = linear-bundled;
          exePath = "/bin/${cliProgram}";
        };
        apps.ci-clippy = fleetApps.apps.ci-clippy;
        apps.ci-fmt = fleetApps.apps.ci-fmt;
        apps.ci-skills-render = flake-utils.lib.mkApp {
          drv = ci-skills-render;
        };
        apps.ci-test = fleetApps.apps.ci-test;
        apps.fetch-upstream = flake-utils.lib.mkApp {
          drv = fetch-upstream;
        };
        apps.link-opencode-skills = flake-utils.lib.mkApp {
          drv = link-opencode-skills;
        };
        apps.prepare-release = fleetApps.apps.prepare-release;
        apps.release = fleetApps.apps.release;
        apps.release-tag = fleetApps.apps.release-tag;
        apps.static-checks = fleetApps.apps.static-checks;

        checks =
          {
            build = linear;
            fmt = fmt-check;
            skills = skills-check;
            release-contract = release-contract-check;
          }
          // lib.optionalAttrs (homebrewArtifact != null) {
            "homebrew-artifact" = homebrewArtifact;
          }
          // lib.optionalAttrs (releaseArtifact != null) {
            "release-artifact" = releaseArtifact;
          };

        devShells.default = pkgs.mkShell {
          inputsFrom = [linear];
          packages = with pkgs; [
            alejandra
            cargo
            cargo-audit
            cargo-deny
            cargo-edit
            cargo-machete
            cargo-nextest
            cargo-outdated
            cargo-semver-checks
            clippy
            jujutsu
            nixd
            pkg-config
            rust-analyzer
            rustc
            rustfmt
            repo-scripts
          ];
        };
      }
    )
    // {
      lib.opencodeSkills = let
        skillsDir = ./skills;
        entries = builtins.readDir skillsDir;
        isSkill = name: type:
          type == "directory" && builtins.pathExists (skillsDir + "/${name}/SKILL.md");
        skillNames = builtins.filter (name: isSkill name entries.${name}) (builtins.attrNames entries);
      in
        builtins.listToAttrs (map (name: {
            inherit name;
            value = builtins.readFile (skillsDir + "/${name}/SKILL.md");
          })
          skillNames);

      overlays.default = final: prev: {
        inherit (self.packages.${prev.system}) linear;
      };
    };
}
