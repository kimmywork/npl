# TSPL4 Chapter 12 in NPL R7RS

R7RS/NPL ports of the extended examples from
*The Scheme Programming Language, Fourth Edition* by R. Kent Dybvig
(MIT Press), Chapter 12. The original examples target R6RS and Chez Scheme;
see [tspl4.md](tspl4.md) for the capability matrix, library
mapping, and the differences encountered while porting.

| Book section | File |
|---|---|
| 12.1 Matrix and vector multiplication | `tspl/matrix.sld` |
| 12.2 Sorting | `tspl/sort.sld` |
| 12.3 A set constructor | `tspl/sets.sld` |
| 12.4 Word frequency counting | `word-frequency.scm` |
| 12.5 Scheme printer | `tspl/printer.sld` |
| 12.6 Formatted output | `tspl/formatted-output.sld` |
| 12.7 A meta-circular interpreter | `tspl/interpreter.sld` |
| 12.8 Defining abstract objects | `tspl/oop.sld` |
| 12.9 Fast Fourier transform | `tspl/fft.sld` |
| 12.10 A unification algorithm | `tspl/unification.sld` |
| 12.11 Multitasking with engines | `tspl/timer.sld`, `tspl/engines.sld` |

Run from this directory so `(tspl ...)` libraries resolve next to the test
program:

```sh
../../build/bin/npli tests.scm
../../build/bin/nplc tests.scm -o /tmp/tspl4-tests && /tmp/tspl4-tests
../../build/bin/npli word-frequency.scm input.txt output.txt
```
