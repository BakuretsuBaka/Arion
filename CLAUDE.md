# Working on Arion

## Development workflow

Follow these steps for every change:

1. Inspect existing implementations and relevant historical fixes: the code,
   its comments ("Not X: …") and `git log` for the files involved.
2. Implement the requested change.
3. Review the diff critically.
4. Examine interactions with other features, such as previews, Jams, Offline
   mode, remixes, downloads and the other tabs.
5. Write regression tests.
6. Run the analyzer and tests: `flutter analyze` and `flutter test`.
7. Commit and push.

## Also part of a change

- A change users can see gets a line in `.github/next-release.md`, in the same
  commit.
- Text shown to users goes through `tr()` and is translated in every file in
  `lib/l10n/`.
- Don't run `dart format` over the code.
