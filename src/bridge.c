#define R_NO_REMAP
#include <R.h>
#include <Rinternals.h>
#include <R_ext/Rdynload.h>
#include <R_ext/Visibility.h>
#include <stdint.h>
#include <string.h>

typedef struct Reader Reader;
extern Reader *rzrds_rs_open(const char *, size_t);
extern const char *rzrds_rs_error(const Reader *);
extern size_t rzrds_rs_count(const Reader *);
extern size_t rzrds_rs_next(Reader *);
extern const unsigned char *rzrds_rs_buffer(const Reader *, size_t, size_t *);
extern const char *rzrds_rs_name(const Reader *, size_t);
extern void rzrds_rs_release(Reader *, size_t);
extern void rzrds_rs_close(Reader *);

static void finalize(SEXP pointer) {
    Reader *reader = R_ExternalPtrAddr(pointer);
    if (reader != NULL) {
        R_ClearExternalPtr(pointer);
        rzrds_rs_close(reader);
    }
}

static Reader *get_reader(SEXP pointer) {
    if (TYPEOF(pointer) != EXTPTRSXP ||
        R_ExternalPtrTag(pointer) != Rf_install("rzrds_reader") ||
        R_ExternalPtrAddr(pointer) == NULL)
        Rf_error("Invalid or closed rzrds reader");
    return R_ExternalPtrAddr(pointer);
}

static SEXP rzrds_open(SEXP path, SEXP threads) {
    if (TYPEOF(path) != STRSXP || XLENGTH(path) != 1 || STRING_ELT(path, 0) == NA_STRING ||
        TYPEOF(threads) != INTSXP || XLENGTH(threads) != 1 || INTEGER(threads)[0] < 0)
        Rf_error("Invalid native reader arguments");
    // Register cleanup before allocating Rust resources; also covers R allocation errors.
    SEXP pointer = PROTECT(R_MakeExternalPtr(NULL, Rf_install("rzrds_reader"), R_NilValue));
    R_RegisterCFinalizerEx(pointer, finalize, TRUE);
    Reader *reader = rzrds_rs_open(Rf_translateCharUTF8(STRING_ELT(path, 0)), (size_t) INTEGER(threads)[0]);
    R_SetExternalPtrAddr(pointer, reader);
    if (rzrds_rs_error(reader)[0] != '\0') {
        SEXP error = PROTECT(Rf_mkString(rzrds_rs_error(reader)));
        finalize(pointer);
        Rf_error("%s", CHAR(STRING_ELT(error, 0)));
    }
    size_t count = rzrds_rs_count(reader);
    if (count > R_XLEN_T_MAX) {
        finalize(pointer);
        Rf_error("Too many ZIP entries for an R list");
    }
    SEXP n = PROTECT(Rf_ScalarReal((double) count));
    Rf_setAttrib(pointer, Rf_install("count"), n);
    UNPROTECT(2);
    return pointer;
}

typedef struct {
    const unsigned char *bytes;
    size_t length;
    size_t offset;
    const char *name;
} Input;

static void in_bytes(R_inpstream_t stream, void *destination, int length) {
    Input *input = stream->data;
    if (length < 0 || (size_t) length > input->length - input->offset)
        Rf_error("Truncated RDS data");
    if (length != 0) memcpy(destination, input->bytes + input->offset, (size_t) length);
    input->offset += (size_t) length;
}

static int in_char(R_inpstream_t stream) {
    unsigned char value;
    in_bytes(stream, &value, 1);
    return value;
}

static SEXP deserialize(void *data) {
    struct R_inpstream_st stream;
    R_InitInPStream(&stream, data, R_pstream_any_format, in_char, in_bytes, NULL, R_NilValue);
    return R_Unserialize(&stream);
}

static SEXP deserialize_error(SEXP condition, void *data) {
    Input *input = data;
    SEXP call = PROTECT(Rf_lang2(Rf_install("conditionMessage"), condition));
    SEXP message = PROTECT(Rf_eval(call, R_BaseEnv));
    Rf_error("ZIP entry '%s': %s", input->name, CHAR(STRING_ELT(message, 0)));
    UNPROTECT(2);
    return R_NilValue;
}

static SEXP rzrds_read(SEXP pointer, SEXP progress) {
    Reader *reader = get_reader(pointer);
    if (progress != R_NilValue && !Rf_isFunction(progress)) Rf_error("Invalid progress callback");
    R_xlen_t count = (R_xlen_t) rzrds_rs_count(reader);
    SEXP result = PROTECT(Rf_allocVector(VECSXP, count));
    SEXP call = PROTECT(progress == R_NilValue ? R_NilValue : Rf_lang1(progress));
    R_xlen_t position = 0;
    while (position < count) {
        R_CheckUserInterrupt();
        size_t n = rzrds_rs_next(reader);
        if (rzrds_rs_error(reader)[0] != '\0') Rf_error("%s", rzrds_rs_error(reader));
        if (n == 0 || n > (size_t) (count - position)) Rf_error("Unexpected end of ZIP archive");
        for (size_t i = 0; i < n; ++i) {
            R_CheckUserInterrupt();
            Input input = {NULL, 0, 0, rzrds_rs_name(reader, i)};
            input.bytes = rzrds_rs_buffer(reader, i, &input.length);
            SEXP object = PROTECT(R_tryCatchError(deserialize, &input, deserialize_error, &input));
            SET_VECTOR_ELT(result, position++, object);
            UNPROTECT(1);
            rzrds_rs_release(reader, i);
            if (call != R_NilValue) Rf_eval(call, R_GlobalEnv);
        }
    }
    UNPROTECT(2);
    return result;
}

static SEXP rzrds_close(SEXP pointer) {
    if (TYPEOF(pointer) != EXTPTRSXP || R_ExternalPtrTag(pointer) != Rf_install("rzrds_reader"))
        Rf_error("Invalid rzrds reader");
    finalize(pointer);
    return R_NilValue;
}

static const R_CallMethodDef call_methods[] = {
    {"rzrds_open", (DL_FUNC) &rzrds_open, 2},
    {"rzrds_read", (DL_FUNC) &rzrds_read, 2},
    {"rzrds_close", (DL_FUNC) &rzrds_close, 1},
    {NULL, NULL, 0}
};

void attribute_visible R_init_rzrds(DllInfo *dll) {
    R_registerRoutines(dll, NULL, call_methods, NULL, NULL);
    R_useDynamicSymbols(dll, FALSE);
    R_forceSymbols(dll, TRUE);
}
