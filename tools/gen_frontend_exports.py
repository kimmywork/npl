#!/usr/bin/env python3
"""Regenerate the export block of lib/scheme/internal/frontend.sld.

The shared reader + expansion frontend is one library: every top-level binding
of the sources it includes, and of its own body, is exported so that the AOT
compiler (src/compiler/main.scm), the evaluator ((scheme internal evaluator))
and the LSP analyzer all consume one definition instead of compiling their own
copy through a private include list.

    python3 tools/gen_frontend_exports.py           # rewrite the block
    python3 tools/gen_frontend_exports.py --check   # fail when it is stale

The export block lives between the two markers below inside the library's
(export ...) form; everything else in the file is hand written.
"""
import os
import sys

SLD = "lib/scheme/internal/frontend.sld"
BEGIN = "; BEGIN GENERATED EXPORTS"
END = "; END GENERATED EXPORTS"


def tokenize(text):
    """Yield (kind, value) for one NPL source text.

    kind is 'lparen', 'rparen', 'atom' or 'string'.  Comments (#| ... |#,
    ; ... eol, #; datum) and character literals (#\\x) are dropped, so a walker
    never sees a paren that belongs to a comment or a string.
    """
    i, n = 0, len(text)
    while i < n:
        c = text[i]
        if c.isspace():
            i += 1
        elif c == ';':
            while i < n and text[i] != "\n":
                i += 1
        elif text.startswith("#|", i):
            depth, i = 1, i + 2
            while i < n and depth:
                if text.startswith("#|", i):
                    depth, i = depth + 1, i + 2
                elif text.startswith("|#", i):
                    depth, i = depth - 1, i + 2
                else:
                    i += 1
        elif text.startswith("#;", i):
            i = skip_datum(text, i + 2)
        elif text.startswith("#\\", i):
            i += 2
            while i < n and not text[i].isspace() and text[i] not in "()":
                i += 1
        elif c == '"':
            j = i + 1
            while j < n and text[j] != '"':
                j += 2 if text[j] == "\\" else 1
            yield ("string", text[i:j + 1])
            i = j + 1
        elif c == "(":
            yield ("lparen", c)
            i += 1
        elif c == ")":
            yield ("rparen", c)
            i += 1
        else:
            j = i
            while j < n and not text[j].isspace() and text[j] not in '()";':
                j += 1
            yield ("atom", text[i:j])
            i = j


def skip_datum(text, i):
    """Return the index after the datum starting at i (#; comment)."""
    n = len(text)
    while i < n and text[i].isspace():
        i += 1
    if i >= n:
        return i
    if text[i] == "(":
        depth = 0
        for kind, _ in tokenize(text[i:]):
            if kind == "lparen":
                depth += 1
            elif kind == "rparen":
                depth -= 1
                if depth == 0:
                    break
        # fall back to a simple paren scan: tokenize cannot report positions
        depth, j = 0, i
        while j < n:
            if text[j] == "(":
                depth += 1
            elif text[j] == ")":
                depth -= 1
                if depth == 0:
                    return j + 1
            elif text[j] == '"':
                j += 1
                while j < n and text[j] != '"':
                    j += 2 if text[j] == "\\" else 1
            j += 1
        return n
    if text[i] == '"':
        j = i + 1
        while j < n and text[j] != '"':
            j += 2 if text[j] == "\\" else 1
        return j + 1
    while i < n and not text[i].isspace() and text[i] not in "()":
        i += 1
    return i


def top_level_forms(text):
    """Yield each top-level form as a list of tokens (the head included)."""
    forms, stack = [], []
    for kind, value in tokenize(text):
        if kind == "lparen":
            stack.append([])
        elif kind == "rparen":
            if stack:
                form = stack.pop()
                if stack:
                    stack[-1].append(form)
                else:
                    forms.append(form)
        elif stack:
            stack[-1].append((kind, value))
    return forms


def form_head(form):
    return form[0][1] if form and form[0][0] == "atom" else None


def defined_names(text):
    """Every top-level binding a form in `text` defines, in source order."""
    names = []
    for form in top_level_forms(text):
        head = form_head(form)
        if head in ("define", "define-syntax") and len(form) > 1:
            target = form[1]
            if isinstance(target, list):
                if target and target[0][0] == "atom":
                    names.append(target[0][1])
            elif target[0] == "atom":
                names.append(target[1])
        elif head == "define-record-type" and len(form) > 3:
            names.extend(record_type_names(form))
    return names


def record_type_names(form):
    """The bindings src/compiler/frontend/derived.scm's define-record-type
    expands to: the type value, an optional constructor, the predicate, and
    one accessor (plus an optional modifier) per field."""
    names = [form[1][1]]
    rest = form[2:]
    if rest and isinstance(rest[0], list):
        constructor = rest[0]
        if constructor and constructor[0][0] == "atom":
            names.append(constructor[0][1])
        rest = rest[1:]
    if rest and rest[0][0] == "atom":
        names.append(rest[0][1])
        rest = rest[1:]
    for spec in rest:
        if not isinstance(spec, list):
            continue
        for item in spec[1:]:
            if isinstance(item, tuple) and item[0] == "atom":
                names.append(item[1])
    return names


def names_of_tokens(forms):
    """defined_names for already tokenized forms."""
    names = []
    for form in forms:
        head = form_head(form)
        if head in ("define", "define-syntax") and len(form) > 1:
            target = form[1]
            if isinstance(target, list):
                if target and target[0][0] == "atom":
                    names.append(target[0][1])
            elif target[0] == "atom":
                names.append(target[1])
        elif head == "define-record-type" and len(form) > 3:
            names.extend(record_type_names(form))
    return names


def library_form(text):
    """The (define-library ...) form of a .sld file."""
    for form in top_level_forms(text):
        if form_head(form) == "define-library":
            return form
    return []


def includes_of(text):
    paths = []
    for form in library_form(text):
        if isinstance(form, list) and form_head(form) == "include":
            for item in form[1:]:
                if isinstance(item, tuple) and item[0] == "string":
                    paths.append(item[1][1:-1])
    return paths


def body_forms(text):
    """The library's own definitions: every form inside its (begin ...) parts,
    plus any definition written directly in the library form."""
    out = []
    for form in library_form(text):
        if not isinstance(form, list):
            continue
        head = form_head(form)
        if head == "begin":
            for inner in form[1:]:
                if isinstance(inner, list):
                    out.append(inner)
        elif head in ("define", "define-syntax", "define-record-type"):
            out.append(form)
    return out


def generated_names(root):
    text = open(os.path.join(root, SLD)).read()
    base = os.path.dirname(os.path.join(root, SLD))
    names, seen = [], set()
    for path in includes_of(text):
        for name in defined_names(open(os.path.join(base, path)).read()):
            if name not in seen:
                seen.add(name)
                names.append(name)
    for name in names_of_tokens(body_forms(text)):
        if name not in seen:
            seen.add(name)
            names.append(name)
    return names


def render(names):
    lines = ["    " + BEGIN,
             "    ; %d names; regenerate with tools/gen_frontend_exports.py" % len(names)]
    lines.extend("    " + name for name in names)
    lines.append("    " + END)
    return "\n".join(lines) + "\n"


def rewrite(root, check):
    path = os.path.join(root, SLD)
    text = open(path).read()
    start = text.index(BEGIN)
    start = text.rindex("\n", 0, start) + 1
    end = text.index(END)
    end = text.index("\n", end) + 1
    if end == start:
        end = text.index("\n", text.index(END)) + 1
    block = render(generated_names(root))
    updated = text[:start] + block + text[end:]
    if check:
        if updated != text:
            sys.stderr.write("%s: generated export block is stale\n" % SLD)
            return 1
        return 0
    if updated != text:
        open(path, "w").write(updated)
    return 0


if __name__ == "__main__":
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    sys.exit(rewrite(root, "--check" in sys.argv[1:]))
