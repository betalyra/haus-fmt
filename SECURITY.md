# Security

## Reporting a vulnerability

Please report it privately with GitHub's form, not in a public issue:
**<https://github.com/betalyra/haus-fmt/security/advisories/new>**

The smallest input and schema that show the problem, the language and the package's version help most.

haus is maintained by a small team with limited time. We look at reports as we can, and can't promise response times or
dates for a fix. There is no bug bounty.

## Versions

Fixes go into the newest release only.

## What to report here

haus is made to read data from strangers, so with the default limits these are worth a private report:

- a crash, a hang, or a use of memory or time far out of proportion to the input;
- memory errors in native code;
- a `Secret` shown without the explicit call that reveals it;
- imports that read files outside the folders they were given;
- text of a document or a schema that becomes code in a generated file.

Anything else, such as two languages that read a document differently, is a normal issue, unless it can be used for an
attack.

haus comes as it is, without warranty: see the [license](LICENSE).
