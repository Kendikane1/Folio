# Search index handoff

The new **prefix search** is live in staging. Index updates now run when the source files change. This sample uses fictional project data to demonstrate the document reader.

## Before release

- [x] Compare results with the previous index.
- [ ] Check the `max_results` limit.
- [ ] Run the smoke tests with a fresh index.

| Item | Status |
| --- | --- |
| Local tests | Passed |
| Staging | In review |

## Reproduction

1. Open the sample workspace.
2. Run the search tests.
3. Compare the results with the staging logs.

```sh
swift test --filter SearchTests
```

> The next build should use the smaller fixture. It contains both hyphenated names and accented characters.

## Open question

Should a title match rank above a more recent body match? The current build gives the title priority. Compare a title-only query with a body-only query before changing the ranking.
