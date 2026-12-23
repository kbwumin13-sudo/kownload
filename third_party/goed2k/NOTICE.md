# Kownload ED2K runtime

This is the MIT-licensed Go library from github.com/monkeyWie/goed2k at
v0.0.0-20260317100435-7a7575cf2447. Only the runtime Go packages, module
metadata and license are included. Kownload changes the receive loop,
source scheduling, direct source import and transfer diagnostics. The
application and the MCP build use this same local module.

Kownload adds ED2K source exchange, server-scoped Low ID callbacks, Kad
callback requests and queue rejoin support. The new code uses the wire
protocol implemented by aMule 3.0.0 as an interoperability reference.

Kownload sends the first queued packet after a server login promptly,
services a single busy download sooner after a burst, and ignores sources
still in backoff when checking for alternatives to a lost supplier.
