#ifndef NPL_PARAMETER_LOCALIZE_H
#define NPL_PARAMETER_LOCALIZE_H

#include "npl.h"

/* (src . copy) cache used while localizing a legacy parameter binding chain
 * for a continuation transfer.  `owner` is the heap transition object when
 * the cache needs a write barrier, or NULL for a C-stack local. */
void npl_parameter_cache_put(NplVal *cache, void *owner, NplVal source,
                             NplVal copy);
NplVal npl_parameter_cache_find(NplVal cache, NplVal source);
int npl_parameter_chain_owned(NplVal source);

/* Localize a chain with the transfer cache.  Preserves head = innermost
 * binding and returns the chain with the extent's leading binding_count
 * nodes removed in *baseline_out. */
NplVal npl_parameter_localize_chain(NplVal source, NplVal *cache, void *owner,
                                    int seed, int reuse_source,
                                    uint32_t binding_count,
                                    NplVal *baseline_out);

#endif
