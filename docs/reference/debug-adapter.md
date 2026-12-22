# Debug Adapter Protocol

Native NPL executables can act as a Debug Adapter Protocol (DAP) server through the linked runtime. Launch the executable separately and configure a DAP client to connect to it; this does not require the LSP, and the runtime is not an editor extension or a general Scheme REPL.

## Connect to a native process

```sh
nplc main.scm -o main
NPL_DAP_PORT=0 NPL_DAP_WAIT=1 ./main
```

`NPL_DAP_PORT=0` chooses an available port on IPv4 loopback. Read the port from `NPL_DAP_LISTENING=<port>` on stderr, then connect to `127.0.0.1:<port>` in your client. A nonzero port requests that specific port. `NPL_DAP_WAIT=1` makes the runtime wait for the debugger's configuration before entering the program; omit it if the program should start immediately.

The client sends `initialize`, followed by `attach` or `launch` as a session request, then sets breakpoints and sends `configurationDone`. Use the source path used at compilation when setting source breakpoints. Keep the listener local and enable it only for debugging.

`NPL_DAP_STDIO=1` selects standard I/O transport instead of TCP. Keep application I/O off the protocol streams in that mode, or choose TCP to separate program I/O from protocol traffic.

## Inspect a stopped program

The runtime reports threads, stack frames, scopes, and variables. It also handles source and exception breakpoints, continue, and stepping. DAP `evaluate` is limited to the runtime's inspection commands, such as `gc`; it does not evaluate arbitrary Scheme expressions.

From a built checkout, run `bash tools/check_p3_dap.sh` for the transport smoke test. See [Debugging and runtime diagnostics](diagnostics.md) for noninteractive crash and scheduler diagnostics.
