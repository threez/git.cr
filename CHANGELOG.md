# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.5] - 2026-12-27

### Fixed

- The `git-cr` command line tool compiles again (`shards build` failed with a
  type error).
- Submodules with a relative URL (`../sub.git`) can be cloned; they failed with
  `Unsupported URL scheme: nil`.
- `file://` and `ssh://` URLs with percent-encoded paths (`/my%20repos/a.git`)
  find the repository.
- `pull`, `reset` and `sync` handle symlinks: deleting one raised an error, and
  added or changed ones were written as regular files. Changes of only the
  executable bit are applied too.
- `pull` no longer fails when the directory of a deleted file is already gone
  locally, when the working tree is reached through a symlink, or when its path
  contains glob characters such as `[`.
- Errors of the `ssh` and `git-upload-pack` processes are reported. Their
  message was always empty, or hidden behind `Unexpected EOF reading packet
  header`. A process that writes a lot to stderr no longer blocks forever.
- Error (`ERR`) packets of the server are reported as `Remote error: ...`.
- Servers that send the service announcement before a protocol v2 response
  (Gitea) are supported.
- A failed clone removes what it created. A retry, for example with credentials
  after an `AuthenticationError`, failed with `Repository already exists`. The
  `ssh` or `git-upload-pack` process is ended as well.
- A clone only records refs whose objects were fetched, including the annotated
  tags of the fetched commits. Refs to missing objects made `git fetch` and
  `git fsck` fail in the clone.
- `pull` and `reset` with a `branch` that is not checked out update only that
  branch. They applied its changes to the working tree of the current branch.
- Submodules pinned to a commit that is not the tip of the default branch can be
  updated; it failed with `Repository is in detached HEAD state`. Submodules that
  were skipped by the clone are cloned when they change.
- `pull` no longer stores an empty pack each time there is nothing to pull.
- Malformed packs and deltas raise `Pack::FileError` instead of `IndexError`,
  `OverflowError` or `ArgumentError`, and no longer make the client allocate
  memory for the object count or size they claim.
- Thin packs that were completed with their base objects have the right object
  count in the header, so `git` can read them.
- Progress messages and LFS pointer candidates that are not valid UTF-8 no
  longer abort the clone.

### Security

- SSH URLs whose user or host starts with `-` (for example
  `-oProxyCommand=...:repo`) are rejected. `ssh` parsed them as options and ran
  the given command locally; a repository could trigger this through the URL of
  a submodule in `.gitmodules`.
- Refs advertised with a malformed name are ignored. The name was used as a path
  in the git directory, so a server could create or append to files outside of it
  with a ref like `refs/heads/../../../x` when cloning with a separate `git_dir`
  or as a submodule.
- Credentials are only sent to submodules on the same server as the parent
  repository. They were sent to any URL listed in `.gitmodules`. Submodules on
  another host that need credentials must now be cloned separately.
- Downloaded LFS objects are checked against the SHA-256 in their pointer file.

## [0.1.2] - 2026-10-11

### Changed

- Pinned the `ameba` dev dependency to `~> 1.7.0` (previously unpinned) and
  upgraded the vendored copy to 1.7.0.
- Standardized `.github/workflows/ci.yml` on the shared two-job template
  (`lint` and `test`), pinning Crystal to 1.20.2, adding shard caching, an
  explicit `crystal tool format --check` step, and an explicit compile check,
  replacing the previous ad-hoc `make` / `make spec` invocations pinned to
  Crystal 1.18.
- Bumped `.github/workflows/pages.yml`'s Crystal version pin to 1.20.2 to
  match the CI workflow.

### Fixed

- Resolved all ameba 1.7.0 lint findings: redundant `nil` in control
  expressions, trailing `rescue` modifiers in specs, and a useless variable
  assignment in `Git::Repository::LockFile.write`.
