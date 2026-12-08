# Security policy

Kappe captures what is on people's screens and keeps every screenshot they take, so a security problem here can expose private information or lose someone's work. Thank you for reporting one privately.

## How to report

Use GitHub's private vulnerability reporting: open https://github.com/vissor-de/kappe/security, choose **Report a vulnerability**, and describe the problem. Only the maintainers can read the report.

Never report a security problem in a public issue, discussion or pull request.

A good report says:

- what Kappe did, or could be made to do, and on which version of Kappe and macOS;
- the steps, files or settings that cause it;
- what data could be exposed, changed or lost.

## What counts

Anything that could make Kappe expose, send, change or lose data it should not. For example:

- a way to make Kappe send a capture, its text or anything about the user's Mac off the Mac;
- a way to make the Kappe connector (`kappe-mcp`) write anything, reach the network, or return captures or notes that its "What Claude can read" switches turn off;
- a way to make Kappe delete a file for good, or move a file outside its Library to the Trash;
- a way to get an update installed that is not signed with Kappe's update key, or an older version installed over a newer one;
- a redaction that looks applied in a saved or copied image but leaves the covered text readable;
- a file name, note or folder change that makes Kappe write outside its Library folder.

A secret that smart redaction does not find, a wrong size or a confusing text is a normal bug: please open an [issue](https://github.com/vissor-de/kappe/issues) for it.

## What to expect

- We confirm that we received your report within 7 days.
- We tell you what we found and what we plan to do within 30 days.
- A fix for a problem that can expose or lose data ships in a new version as soon as it is ready, delivered through the app's update check.
- We credit you in the release notes, unless you would rather not be named.

Please give us a reasonable time to fix the problem before you share details publicly.

## Supported versions

Only the latest version of Kappe receives security fixes.
