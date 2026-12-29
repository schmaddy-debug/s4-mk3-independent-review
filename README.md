# S4 MK3 Bridge 0.6.0-beta.1 | independent comparison

This is a local review draft. No repository, workflow run, paid service or deployment is needed for review. The script refuses a normal desktop session. It targets a disposable standard GitHub-hosted Windows Server 2025 x64 VM. The build requires no access to local hardware, Traktor, a MIDI driver, or a djay account.

## Spending and permissions

Zero spending is authorized. GitHub currently provides free standard runners for public repositories. This job skips private/internal repositories and non-default branches. Use only a dedicated public repository with standard hosted runners and no custom runner sharing the label. Verify the free terms before enabling Actions. Keep paid usage disabled or a zero hard spending limit. Stop if payment or a larger runner would be needed. A YAML file cannot set account billing controls.

The only trigger is workflow_dispatch. GitHub permits manual dispatch through its UI or API. No push, pull request, scheduled or chained trigger exists. No personal credentials, secrets, custom tokens, external storage, release publication, caches or artifact uploads are configured. Checkout uses the ephemeral GitHub token with contents read access and disables persisted credentials. The build has ordinary runner network access and can execute dependency build scripts. Never add secrets or attach a self-hosted runner. Workflow code, logs and summaries in a public repository are public. The only retained outputs are ordinary job logs and the summary. Select one-day log retention in the dedicated repository if desired before dispatch. No downloadable build survives cleanup.

## Future procedure after separate approval

1. Review this directory only. In a new dedicated repository, place README.md, .github/workflows/compare.yml and review/Compare-S4.ps1 at their existing relative paths on its default branch. Never publish the enclosing directory, device logs or downloaded executables.
2. Review spending controls, Actions policy, source hashes and all changes on the default branch. Use Actions > S4 MK3 portable comparison > Run workflow on the default branch only after authorizing the remote build. A skipped job means a guard prevented a build.
3. The job verifies the upstream source archive, both lockfiles, Microsoft SDK ZIP, MIDI NuGet package and 628-file reference ZIP. The published archive is read as data only. It restores locked packages on the VM and publishes the self-contained x64 desktop application. It compiles the Rust worker, then invokes this newly built worker twice solely to generate the two BLOOP mappings. This is executable code and requires future authorization. The desktop app, published executables, live bridge, installer and hardware tests are never launched by this workflow.
4. Inspect the first failing step. If inventory completed, find BEGIN S4 INVENTORY CSV through END S4 INVENTORY CSV in the job log. Copy the CSV lines without timestamps. Each path has a category, status and both SHA-256 inventories. Missing means published only. Extra means built only. Changed means unequal contents. Paths are compared case-insensitively using slash separators. The workflow rejects duplicate paths, checks the reference count and compares the union of paths. The summary counts discrepancies. Any difference intentionally fails the job after reporting. A failure before CSV output is inconclusive. No comparison has yet run.
5. Cancel a future run from Actions if needed. Delete its logs or run after reviewing results. Disable the workflow or remove the three review files to withdraw it. The hosted machine is disposable. No local installation or rollback is involved.

## Pins and unresolved differences

- Source commit d63770c0ae136d99d1a7a98571288ce86698f713, exact archive SHA-256, Cargo.lock and packages.lock.json are verified in the script. A GitHub archive repack can change its digest. Investigate any mismatch before changing a pin. Cargo locks Encdr at 5d7a689ca5789161b3efd1b2049d7e54504fe881 and the tree includes modified Mio. Restore uses a fresh package directory. The MIDI SDK 0.99.92-preview.11 comes from Microsoft's GitHub release because the matching NuGet.org URL returned 404. Its SHA-256 and lockfile SHA-512 were checked during preparation.
- .NET SDK 10.0.403 is pinned by SHA-512. The project targets .NET runtime 10.0.14 and Windows SDK reference package 10.0.26100.57. Rust 1.95.0 is an independent fixed choice because upstream specifies stable with a 1.88 minimum. The original Rust compiler is unknown. The runner image, rustup bootstrap, MSVC 14.44 patch level and system libraries are not immutable. The job checks the SDK and compiler family and logs resolved versions. Missing toolsets, inaccessible Git dependencies, incompatible crates or missing NuGet packs must be reviewed, never silently upgraded.
- The pinned revision contains shell scripts and no ready-to-run Actions workflow. This adaptation uses native Windows MSVC with static CRT for the worker. Upstream uses cargo-xwin, LLVM, retained sysroot, cached SDK/CRT and offline dependencies. Different compiler paths, linker metadata, PDBs and native libraries can change hashes. Standard runner disk capacity and the 45-minute timeout are untested.
- The ZIP is a disposable comparison build. It includes the host, worker, both generated mappings, project resources and available notices. The upstream reviewed license inventory and retained package cache are unavailable. This job does not reuse published files to make hashes match. Expect missing notices (390 files in the reference notices tree), license manifests, PACKAGE-STATUS.txt and the timestamped runtime-manifest.json. Do not redistribute this build. No optional screen helper payload is requested, consistent with the reference manifest. Differences in executables, DLLs and mappings require individual review even if metadata discrepancies are expected.
- Exact file equality would establish matching bytes for those files only. This check provides no publisher signature, malware verdict, or functional certification. Keep SmartScreen, Defender and other protections enabled.

## Review references

- [Source and build scripts](https://github.com/jtoronto/S4MK3-HID-MIDI-BRIDGE/tree/d63770c0ae136d99d1a7a98571288ce86698f713/windows)
- [Published assets](https://github.com/jtoronto/S4MK3-HID-MIDI-BRIDGE/releases/expanded_assets/v0.6.0-beta.1)
- [Microsoft MIDI SDK](https://github.com/microsoft/MIDI/releases/tag/inbox-preview-11)
- [.NET release metadata](https://dotnetcli.blob.core.windows.net/dotnet/release-metadata/10.0/releases.json)
- [GitHub runner availability](https://docs.github.com/en/actions/reference/runners/github-hosted-runners)
- [GitHub Actions billing](https://docs.github.com/en/billing/concepts/product-billing/github-actions)

