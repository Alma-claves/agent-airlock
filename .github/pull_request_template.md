<!--
How to write this is in section 3 of docs/CONTRIBUTING.md. Do not remove a section that does not apply. Write None in it.
The base is develop. Only release and hotfix PRs go to main. What differs is in section 5 of the same document.
-->

## Summary

<!-- What changes and why, in one to three sentences -->

## Changes

<!-- A list of what changes and how, not only the names of the files -->

-

## What does not change

<!-- Things that a reviewer might wonder about -->

## Effect on users

<!-- What changes when users install again, and what they have to do. For a change that widens what is allowed, always write what becomes possible and why -->

## Tests

<!-- Only the commands you actually ran, with the results as printed. For what you did not run, the reason -->

| Command | Result |
|---|---|
| `sh tests/run.sh` | |
| `TEST_SHELL=/bin/dash /bin/dash tests/run.sh` | |

## Review

<!-- The reviews done before the PR and how the findings were handled. For a finding you did not fix, the reason -->

## Checklist

- [ ] The base is right (`develop`; only releases and hotfixes go to `main`)
- [ ] All the tests pass with both `/bin/sh` and `/bin/dash`
- [ ] A change that matters to users is in both the English and the Japanese changelog (for releases and hotfixes, under the heading of the version)
- [ ] A change to a document, a skill, or the rules is in both the English and the Japanese version
- [ ] Nothing that must not be public is in the diff or the commit messages
