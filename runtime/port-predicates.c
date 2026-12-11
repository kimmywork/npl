#include "port.h"

NplVal npl_port_p(NplVal value)
{
    return (npl_is_boxed(value) && npl_header(value)->tag == BOX_PORT)
        ? npl_true() : npl_false();
}
NplVal npl_input_port_p(NplVal value)
{
    return (npl_is_boxed(value) && npl_header(value)->tag == BOX_PORT &&
            (((NplPort *)npl_header(value))->mode & NPL_PORT_INPUT) != 0)
        ? npl_true() : npl_false();
}
NplVal npl_output_port_p(NplVal value)
{
    return (npl_is_boxed(value) && npl_header(value)->tag == BOX_PORT &&
            (((NplPort *)npl_header(value))->mode & NPL_PORT_OUTPUT) != 0)
        ? npl_true() : npl_false();
}
NplVal npl_input_port_open_p(NplVal value)
{
    return (npl_is_boxed(value) && npl_header(value)->tag == BOX_PORT &&
            (((NplPort *)npl_header(value))->mode &
             (NPL_PORT_INPUT | NPL_PORT_CLOSED)) == NPL_PORT_INPUT)
        ? npl_true() : npl_false();
}
NplVal npl_output_port_open_p(NplVal value)
{
    return (npl_is_boxed(value) && npl_header(value)->tag == BOX_PORT &&
            (((NplPort *)npl_header(value))->mode &
             (NPL_PORT_OUTPUT | NPL_PORT_CLOSED)) == NPL_PORT_OUTPUT)
        ? npl_true() : npl_false();
}
NplVal npl_textual_port_p(NplVal value)
{
    return (npl_is_boxed(value) && npl_header(value)->tag == BOX_PORT &&
            (((NplPort *)npl_header(value))->mode & NPL_PORT_TEXTUAL) != 0)
        ? npl_true() : npl_false();
}
NplVal npl_binary_port_p(NplVal value)
{
    return (npl_is_boxed(value) && npl_header(value)->tag == BOX_PORT &&
            (((NplPort *)npl_header(value))->mode & NPL_PORT_BINARY) != 0)
        ? npl_true() : npl_false();
}
