/*
 * tls_stub.c — Zero-dependency stub for (npl tls) when NPL_ENABLE_TLS=OFF.
 *
 * Keeps libnpl_tls.a / libnpl_tls.{so,dylib,dll} linkable so (npl http) and
 * offline builds continue to work without Mbed TLS while tls-available?
 * returns #f and every TLS operation reports an explicit unsupported code.
 */
#include "npl.h"

#define NPL_TLS_UNSUPPORTED (-99)

NplVal npl_tls_available(NplVal ignored)
{
    (void)ignored;
    return npl_false();
}

NplVal npl_tls_version(NplVal buf_val)
{
    (void)buf_val;
    return npl_fixnum(NPL_TLS_UNSUPPORTED);
}

NplVal npl_tls_config_new(NplVal ignored)
{
    (void)ignored;
    return npl_fixnum(NPL_TLS_UNSUPPORTED);
}

NplVal npl_tls_config_free(NplVal cfg_val)
{
    (void)cfg_val;
    return npl_fixnum(NPL_TLS_UNSUPPORTED);
}

NplVal npl_tls_config_set_verify(NplVal cfg_val, NplVal verify_val)
{
    (void)cfg_val;
    (void)verify_val;
    return npl_fixnum(NPL_TLS_UNSUPPORTED);
}

NplVal npl_tls_config_add_ca_pem(NplVal cfg_val, NplVal pem_val)
{
    (void)cfg_val;
    (void)pem_val;
    return npl_fixnum(NPL_TLS_UNSUPPORTED);
}

NplVal npl_tls_config_load_system_ca(NplVal cfg_val)
{
    (void)cfg_val;
    return npl_fixnum(NPL_TLS_UNSUPPORTED);
}

NplVal npl_tls_session_new(NplVal cfg_val, NplVal host_val)
{
    (void)cfg_val;
    (void)host_val;
    return npl_fixnum(NPL_TLS_UNSUPPORTED);
}

NplVal npl_tls_session_free(NplVal sess_val)
{
    (void)sess_val;
    return npl_fixnum(NPL_TLS_UNSUPPORTED);
}

NplVal npl_tls_session_guard_push(NplVal sess_val)
{
    (void)sess_val;
    return npl_fixnum(NPL_TLS_UNSUPPORTED);
}

NplVal npl_tls_session_guard_pop(NplVal ignored)
{
    (void)ignored;
    return npl_fixnum(NPL_TLS_UNSUPPORTED);
}

NplVal npl_tls_feed(NplVal sess_val, NplVal bv_val, NplVal start_val,
                    NplVal len_val)
{
    (void)sess_val;
    (void)bv_val;
    (void)start_val;
    (void)len_val;
    return npl_fixnum(NPL_TLS_UNSUPPORTED);
}

NplVal npl_tls_out_pending(NplVal sess_val)
{
    (void)sess_val;
    return npl_fixnum(NPL_TLS_UNSUPPORTED);
}

NplVal npl_tls_drain(NplVal sess_val, NplVal bv_val, NplVal max_val)
{
    (void)sess_val;
    (void)bv_val;
    (void)max_val;
    return npl_fixnum(NPL_TLS_UNSUPPORTED);
}

NplVal npl_tls_handshake(NplVal sess_val)
{
    (void)sess_val;
    return npl_fixnum(NPL_TLS_UNSUPPORTED);
}

NplVal npl_tls_read(NplVal sess_val, NplVal bv_val, NplVal start_val,
                    NplVal len_val)
{
    (void)sess_val;
    (void)bv_val;
    (void)start_val;
    (void)len_val;
    return npl_fixnum(NPL_TLS_UNSUPPORTED);
}

NplVal npl_tls_write(NplVal sess_val, NplVal bv_val, NplVal start_val,
                     NplVal len_val)
{
    (void)sess_val;
    (void)bv_val;
    (void)start_val;
    (void)len_val;
    return npl_fixnum(NPL_TLS_UNSUPPORTED);
}

NplVal npl_tls_close_notify(NplVal sess_val)
{
    (void)sess_val;
    return npl_fixnum(NPL_TLS_UNSUPPORTED);
}

NplVal npl_tls_peer_verified(NplVal sess_val)
{
    (void)sess_val;
    return npl_fixnum(NPL_TLS_UNSUPPORTED);
}

NplVal npl_tls_info(NplVal sess_val, NplVal kind_val, NplVal buf_val)
{
    (void)sess_val;
    (void)kind_val;
    (void)buf_val;
    return npl_fixnum(NPL_TLS_UNSUPPORTED);
}

NplVal npl_tls_error_string(NplVal code_val, NplVal buf_val)
{
    (void)code_val;
    (void)buf_val;
    return npl_fixnum(NPL_TLS_UNSUPPORTED);
}

NplVal npl_tls_open_count(NplVal ignored)
{
    (void)ignored;
    return npl_fixnum(0);
}
