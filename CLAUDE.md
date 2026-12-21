# Bookscroll

## Keep everything up to date

The owner wants `main` and the installable build to be current after each piece of work:

1. Commit to the session's working branch and run the tests that cover the change (`ci.yml`, by hand).
2. Fast-forward `main` to the tested commit. Never force-push `main`.
3. Run `altstore.yml` so the AltStore IPA (release `altstore`) is built from the same commit.

If a test still fails, say so plainly before or with the push.

## Tests

- There is no Swift toolchain in the cloud container: GitHub Actions is the only compiler.
- `ci.yml` takes space-separated test ids in `only`. One run at a time per branch: a new run cancels the one before it.
- Add each new user-visible string to `Localizable.xcstrings`.
