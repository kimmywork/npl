/* In-process QBE 1.3 static library entry point for nplc (P2.3).
 *
 * Mirrors external/qbe-1.3/main.c so nplc compiles .ssa -> .s directly
 * inside the compiler process without spawning a subprocess. */

#include "all.h"
#ifndef Deftgt
#include "config.h"
#endif

extern Target T_amd64_sysv;
extern Target T_amd64_apple;
extern Target T_amd64_win;
extern Target T_arm64;
extern Target T_arm64_apple;
extern Target T_rv64;

Target T;

char debug['Z'+1] = {0};

static FILE *embed_outf;

static void
embed_data(Dat *d)
{
	emitdat(d, embed_outf);
	if (d->type == DEnd) {
		fputs(T.windows ? "# end data\n\n" : "/* end data */\n\n", embed_outf);
		freeall();
	}
}

static void
embed_func(Fn *fn)
{
	uint n;

	T.abi0(fn);
	fillcfg(fn);
	filluse(fn);
	promote(fn);
	filluse(fn);
	ssa(fn);
	filluse(fn);
	ssacheck(fn);
	fillalias(fn);
	loadopt(fn);
	filluse(fn);
	fillalias(fn);
	coalesce(fn);
	filluse(fn);
	filldom(fn);
	ssacheck(fn);
	gvn(fn);
	fillcfg(fn);
	simplcfg(fn);
	filluse(fn);
	filldom(fn);
	gcm(fn);
	filluse(fn);
	ssacheck(fn);
	if (T.cansel) {
		ifconvert(fn);
		fillcfg(fn);
		filluse(fn);
		filldom(fn);
		ssacheck(fn);
	}
	T.abi1(fn);
	simpl(fn);
	fillcfg(fn);
	filluse(fn);
	T.isel(fn);
	fillcfg(fn);
	filllive(fn);
	fillloop(fn);
	fillcost(fn);
	spill(fn);
	rega(fn);
	fillcfg(fn);
	simpljmp(fn);
	fillcfg(fn);
	assert(fn->rpo[0] == fn->start);
	for (n = 0;; n++)
		if (n == fn->nblk - 1) {
			fn->rpo[n]->link = 0;
			break;
		} else
			fn->rpo[n]->link = fn->rpo[n + 1];
	T.emitfn(fn, embed_outf);
	fprintf(embed_outf, T.windows ? "# end function %s\n\n"
		: "/* end function %s */\n\n", fn->name);
	freeall();
}

static void
embed_dbgfile(char *fn)
{
	emitdbgfile(fn, embed_outf);
}

int
npl_qbe_compile_ssa_file(const char *ssa_path, const char *asm_path)
{
	FILE *inf;

	if (!ssa_path || !asm_path)
		return 1;
	T = Deftgt;
	embed_outf = fopen(asm_path, "w");
	if (!embed_outf) {
		fprintf(stderr, "qbe: cannot open '%s'\n", asm_path);
		return 1;
	}
	inf = fopen(ssa_path, "r");
	if (!inf) {
		fprintf(stderr, "qbe: cannot open '%s'\n", ssa_path);
		fclose(embed_outf);
		embed_outf = NULL;
		return 1;
	}
	parse(inf, (char *)ssa_path, embed_dbgfile, embed_data, embed_func);
	fclose(inf);
	T.emitfin(embed_outf);
	if (fclose(embed_outf) != 0) {
		embed_outf = NULL;
		return 1;
	}
	embed_outf = NULL;
	return 0;
}
