/* Native TypedData node prototype (#185/#147/#187 converged):
 * wrapper objects with the C pointer embedded (no FFI::Pointer per
 * node), hot reads (name/content/attribute) called directly in C
 * via dlsym on the FFI-loaded library, and children constructed in
 * bulk — one cache round-trip, zero Ruby frames, zero FFI
 * marshaling per node. */
#include <ruby.h>
#include <ruby/encoding.h>
#include <ruby/ractor.h>
#include <stdint.h>
#include <string.h>

#ifdef _WIN32
#include <windows.h>
#else
#include <dlfcn.h>
#endif

typedef const char *(*elem_name_fn)(void *);
typedef const char *(*text_content_fn)(void *);
/* Engine node-kind ids (leptris_node_get_type) — hoisted above the
 * read accessors so every dispatch shares one spelling. */
#define WS_NODE_ELEMENT 0
#define WS_NODE_TEXT 1
#define WS_NODE_COMMENT 2
#define WS_NODE_CDATA 3
#define WS_NODE_PI 4
#define WS_NODE_DOCTYPE 5

typedef const char *(*attr_fn)(void *, const char *);
typedef size_t (*children_ex_fn)(void *, void **, int *, size_t);
typedef int (*node_type_fn)(void *);
typedef void *(*next_sibling_fn)(void *);
typedef void *(*prev_sibling_fn)(void *);
typedef void *(*parent_fn)(void *);
typedef const char *(*elem_prefix_fn)(void *);
typedef const char *(*elem_ns_fn)(void *);
typedef size_t (*xp_count_fn)(void *);
typedef size_t (*xp_nodes_ex_fn)(void *, void **, int *, size_t);
typedef int (*xp_node_kind_fn)(void *, int);
typedef const char *(*xp_node_name_fn)(void *, int);
typedef const char *(*xp_node_value_fn)(void *, int);
typedef void *(*xp_node_get_fn)(void *, size_t);
typedef int (*xp_bool_fn)(void *);
typedef double (*xp_num_fn)(void *);
typedef char *(*xp_str_fn)(void *);
typedef const char *(*ns_decl_fn)(void *, size_t);
typedef void *(*doc_root_fn)(void *);
typedef int (*doc_freeze_fn)(void *);
typedef size_t (*serialize_into_fn)(void *, char *, size_t, void *, void *);
typedef char *(*serialize_ext_sized_fn)(void *, const void *, const void *, size_t);
typedef char *(*serialize_ext_fn)(void *, const void *, const void *);
typedef char *(*doc_serialize_html_fn)(void *, const void *);
typedef int (*ns_count_fn)(void *);
typedef void *(*attr_first_fn)(void *);
typedef void *(*attr_next_fn)(void *);
typedef const char *(*attr_name_fn)(void *);
typedef const char *(*attr_value_fn)(void *, void *);
typedef size_t (*attr_pairs_fn)(void *, const char **, const char **,
                                void **, size_t);
typedef unsigned int (*node_line_fn)(void *);
typedef size_t (*node_offset_fn)(void *);
typedef const char *(*element_text_fn)(void *);
typedef void *(*doc_create_fn)(void);
typedef void *(*elem_create_fn)(void *, const char *);
typedef void *(*elem_new_attrs_fn)(void *, const char *, const char **,
                                   const char **, size_t);
typedef void *(*text_create_fn)(void *, const char *);
typedef void *(*create_child_fn)(void *, const char *);
typedef int (*append_child_fn)(void *, void *);
typedef int (*append_child_installed_fn)(void *, void *, void **);
typedef int (*set_attr_fn)(void *, const char *, const char *);
typedef int (*set_root_fn)(void *, void *);
typedef void (*doc_free_fn)(void *);
typedef int (*doc_unabsorb_fn)(void *);

static elem_name_fn f_elem_name;
static text_content_fn f_text_content;
static attr_fn f_attr;
static children_ex_fn f_children_ex;
static node_type_fn f_node_type;
static next_sibling_fn f_next_sibling;
static prev_sibling_fn f_prev_sibling;
static parent_fn f_parent;
static elem_prefix_fn f_elem_prefix;
static elem_ns_fn f_elem_ns;
static ns_decl_fn f_ns_decl_prefix, f_ns_decl_uri;
static xp_count_fn f_xp_count;
static xp_nodes_ex_fn f_xp_nodes_ex;
static xp_node_kind_fn f_xp_node_kind;
static xp_node_name_fn f_xp_node_name;
static xp_node_value_fn f_xp_node_value;
static xp_node_get_fn f_xp_node_get;
static xp_bool_fn f_xp_bool;
static xp_num_fn f_xp_num;
static xp_str_fn f_xp_str;
static doc_root_fn f_doc_root;
static doc_freeze_fn f_doc_freeze;
/* Optional face (engine 1.9.470+): the owner element of a synthetic
 * attribute/namespace result node. NULL on older engines — the bulk
 * materializer then leaves @parent nil, the pre-#679 behavior. */
static void *(*f_xp_node_owner)(void *, size_t);
static serialize_ext_sized_fn f_doc_serialize_xml;
static serialize_ext_sized_fn f_elem_serialize_ext_sized;
static serialize_ext_fn f_elem_serialize_ext;
static doc_serialize_html_fn f_doc_serialize_html;
static serialize_into_fn f_elem_serialize;
static ns_count_fn f_elem_ns_count;
static attr_first_fn f_attr_first;
static attr_next_fn f_attr_next;
static attr_name_fn f_attr_name;
static attr_value_fn f_attr_value;
static const char *(*e_attr_ns_uri)(void *);
static attr_pairs_fn f_attr_pairs;
static node_line_fn f_node_line;
static node_offset_fn f_node_offset;
static element_text_fn f_element_text;
static doc_create_fn f_doc_create;
static elem_create_fn f_elem_create;
static elem_new_attrs_fn f_elem_new_with_attrs;
static text_create_fn f_text_create;
static create_child_fn f_create_child;
static append_child_fn f_append_child;
static append_child_installed_fn f_append_child_installed;
static append_child_fn f_prepend_child, f_insert_after, f_insert_before;
typedef void *(*elem_new_attrs_fn)(void *, const char *, const char **,
                                   const char **, size_t);
static elem_new_attrs_fn f_elem_new_with_attrs;
static set_attr_fn f_set_attr;
typedef int (*xp_type_fn)(void *);
typedef void (*xp_free_fn)(void *);
typedef void *(*first_child_fn)(void *);
typedef const char *(*node_str_fn)(void *);
static xp_type_fn f_xp_type;
static xp_free_fn f_xp_free;
static first_child_fn f_first_child;
static node_str_fn f_comment_content, f_cdata_content, f_pi_target,
                   f_pi_data;
typedef int (*set_str_fn)(void *, const char *);
typedef int (*node_unlink_fn)(void *);
typedef int (*traverse_cb_fn)(void *, void *);
typedef int (*traverse_fn)(void *, int, traverse_cb_fn, void *);
typedef void (*visit_cb_fn)(void *, void *, int, int);
typedef void (*visit_fn)(void *, visit_cb_fn, void *);
typedef void (*free_str_fn)(void *);
typedef const char *(*node_xpath_fn)(void *);
typedef void *(*elem_copy_fn)(void *, void *);
typedef void *(*parse_str_fn)(const char *, size_t, void *);
typedef void *(*parse_frag_fn)(const char *, size_t, void *, int *);
typedef const char *(*last_err_fn)(void);
typedef const char *(*status_str_fn)(int);

/* ==== SAX single transport (leptris-ruby SAX parity round) ====
 * The engine's SAX handler struct — mirrors
 * include/leptris/sax/sax.h field order. */
struct engine_sax_handler {
    void (*start_document)(void*);
    void (*end_document)(void*);
    void (*start_element)(void*, const char*, const char**);
    void (*end_element)(void*, const char*);
    void (*characters)(void*, const char*, size_t);
    void (*comment)(void*, const char*);
    void (*cdata)(void*, const char*);
    void (*processing_instruction)(void*, const char*, const char*);
    void (*start_prefix_mapping)(void*, const char*, const char*);
    void (*end_prefix_mapping)(void*, const char*);
    void (*error)(void*, const char*, int, int);
};
typedef int (*sax_parse_fn)(const char*, size_t, struct engine_sax_handler*, void*);
typedef void* (*sax_create_fn)(struct engine_sax_handler*, void*);
typedef int (*sax_feed_fn)(void*, const char*, size_t, int);
typedef void (*sax_pfree_fn)(void*);
typedef void (*sax_flags_fn)(void*, unsigned);
static sax_parse_fn f_sax_parse;
static sax_create_fn f_sax_create;
static sax_feed_fn f_sax_feed;
static sax_pfree_fn f_sax_pfree;
static sax_flags_fn f_sax_set_flags;

static set_str_fn f_elem_set_name, f_elem_set_text, f_text_set_content;
static node_unlink_fn f_node_unlink;
static traverse_fn f_node_traverse;
static visit_fn f_node_visit;
static visit_fn f_node_visit_entering;
static free_str_fn f_free_str;
static node_xpath_fn f_node_xpath;
static elem_copy_fn f_elem_copy;
static parse_str_fn f_parse_str;
static parse_frag_fn f_parse_frag;
/* LeptrisParseOptions mirror (frozen layout since 1.9.0: flags,
 * strict_mode, max_depth, recover — the FFI ParseOptionsStruct
 * shape). Only recover is ever set: the recover-default parse
 * (ruby#465) routes through the ex face on the C side. */
struct leptris_parse_opts_mirror {
    int flags;
    int strict_mode;
    int max_depth;
    int recover;
};
typedef void *(*parse_str_ex_fn)(const char *, size_t,
                                 struct leptris_parse_opts_mirror *, void *);
static parse_str_ex_fn f_parse_str_ex;
static last_err_fn f_last_err;
static status_str_fn f_status_str;
static set_root_fn f_set_root;
static doc_free_fn f_doc_free;
/* leptris-ruby#784: optional engine face (NULL on engines before the
 * symbol) — releases an absorb link that borrowed nothing. */
static doc_unabsorb_fn f_doc_unabsorb;
/* Batch subtree/tree construction (leptris#2609): optional faces
 * (NULL on engines before the build API). The packed entries carry
 * the whole row table in one crossing; the row-table entries and the
 * ABI accessors are attached for the surface lockstep audit. */
typedef void *(*build_subtree_packed_fn)(void *parent, const void *blob,
                                         size_t blob_len, const void *opts,
                                         int *status);
typedef void *(*document_build_packed_fn)(const void *blob, size_t blob_len,
                                          const void *opts, int *status);
typedef void *(*build_subtree_fn)(void *parent, const void *rows,
                                  size_t row_count, const void *opts,
                                  int *status);
typedef void *(*document_build_fn)(const void *rows, size_t row_count,
                                   const void *opts, int *status);
static build_subtree_packed_fn f_build_subtree_packed;
static document_build_packed_fn f_document_build_packed;
static build_subtree_fn f_build_subtree;
static document_build_fn f_document_build;
static uint32_t (*f_build_abi_version)(void);
static size_t (*f_build_row_struct_size)(void);
static size_t (*f_build_attr_struct_size)(void);
static size_t (*f_build_options_struct_size)(void);

static VALUE c_native_node;
static VALUE c_sax_parser;
/* Ivar reads (TODO.perf/07 tail): the binding Document keeps the
 * C address and the caches in plain ivars, so the hot C faces skip
 * rb_funcall dispatch entirely. */
static ID id_iv_c_address, id_iv_native_cache, id_iv_binding_cache;
static ID id_iv_token_cache;
static ID id_iv_version, id_iv_readonly, id_address;
/* #2604: wrapper-builder ivar names interned once — rb_iv_set(str)
 * interns the name on every call. */
static ID id_iv_freed, id_iv_c_ptr;
static ID id_iv_nn_content, id_iv_nn_content_ver;
static ID id_iv_nn_attrs, id_iv_nn_attrs_ver;
static ID id_child_klasses;
static VALUE c_use_after_free_error;
/* ruby#476: rb_cObject / rb_e* are DATA symbols — under the newer
 * macOS linker's chained fixups a -undefined dynamic_lookup DATA
 * import binds at LOAD and fails ("Symbol not found: _rb_cObject")
 * on interpreters whose main executable does not re-export them
 * (mise builds). Function imports bind lazily and always resolve,
 * so these four resolve at INIT via rb_path2class into statics. */
static VALUE c_object, c_arg_error, c_type_error, c_runtime_error;

static VALUE native_cache_of(VALUE document);
static void resolve_binding_classes(void);
static VALUE binding_cache_of(VALUE document);
static VALUE binding_klass_for(int kind);
static VALUE c_iteration_scope;
static VALUE c_leptris_error;
static VALUE c_b_document, c_b_freed, c_ffi_pointer;
/* BulkIdentityRows resolves lazily like the binding classes: the
 * module lives in native_layer.rb, which optional consumers load. */
static VALUE c_bulk_rows_mark = Qundef;
static ID id_bulk_rows_mark;
static ID id_ptr_new, id_freed_new, id_alive;
static ID id_iv_c_address, id_iv_document, id_iv_parent;
static ID id_iv_mx_context, id_iv_mx_adapter, id_iv_mx_native;
static ID id_cs_factory, id_af_factory;
static ID id_iv_structure_memoizable, id_iv_native_fast;
static ID id_iv_pub_document, id_iv_addr_reads_fast, id_iv_node_type;
/* Embedded consumer-contract slots / hot walk children (#808). */
static VALUE c_moxml_node_set;
static VALUE m_moxml_node;
static ID id_children_generation, id_doc_state_stamp;
static ID id_children_ruby, id_elements_ruby, id_text_ruby, id_each_ruby;
static ID id_nodes, id_iv_parent_node, id_iv_prewrapped, id_iv_adopted_gen;
static void check_status_c(int st);

#define NT_ELEMENT 0

struct native_node {
    void *ptr;
    VALUE document;
    /* Single-slot read memos (#204 ask 1): the last attribute
     * query and the last content, stamped with the document's
     * mutation version (a Fixnum immediate — pointer compare).
     * Slot beats the hash memo on repeat reads of one name. */
    VALUE attr_key, attr_val, attr_ver;
    VALUE content_val, content_ver;
    /* Walk-read memos (leptris-ruby#530): the element name and the
     * children list, the two reads a tree walk pays per node. The
     * children memo is what the subtree prime (#527 machinery)
     * fills; the version stamp retires both on any mutation. The
     * children list is SHARED with callers until the version moves
     * (the mutation that would invalidate it also retires the
     * memo) — treat it as read-only, like an interned String. */
    VALUE name_val, name_ver;
    VALUE children_val, children_ver;
    /* Element-children memo (leptris-ruby#2608): the element-only
     * child list — filled by the element-only subtree prime on a
     * registered consumer document, by filtering children_val when
     * the children memo is already warm, or by the per-node fetch.
     * Version-stamped like children_val and sharing its read-only
     * contract: the list stays valid (and the same object) until the
     * document's mutation version moves. */
    VALUE elems_val, elems_ver;
    /* Shape (b) hydration (leptris-ruby#631): the flat attribute
     * pairs array in exactly nf_attribute_pairs' shape, filled by
     * the subtree prime — the walk+read lane's attribute reads
     * answer from the crossing instead of a per-element pairs
     * crossing. Version-stamped like the other memos. */
    VALUE attrs_val, attrs_ver;
    /* Embedded consumer-contract state (leptris-ruby#808): the
     * moxml walk contract's per-wrapper slots (context, adapter,
     * native, node type, parent link, document stamp and its
     * children-generation stamp, children memo and its generation)
     * live in C so a TypedData wrapper takes no Ruby ivar table on
     * the cold walk — each wrapper's first ivar write allocates a
     * hidden fields object (two per wrapper measured). Zero-filled
     * memory (Qfalse) = unset; set slots hold Ruby values and are
     * marked in nn_mark. Accessed only through the contract_*
     * methods, defined for moxml's Identity/hot wrapper classes. */
    VALUE mx_native, mx_context, mx_adapter, mx_node_type;
    VALUE mx_parent, mx_stamp, mx_stamp_gen;
    VALUE mx_children, mx_children_gen;
    /* Element-children hot face memo (#2608): the prewrapped NodeSet
     * and the children generation it was built at, the element-only
     * counterpart of mx_children/mx_children_gen. The document-state
     * stamp slots above are shared with the children face. */
    VALUE mx_elems, mx_elems_gen;
    /* The Ractor-local serialize epoch at which mx_stamp was resolved
     * (leptris-ruby#808): moxml bumps it whenever a document's entity
     * state may have moved, so an inherited stamp is only trusted while
     * both the children generation and the epoch still match. */
    unsigned long mx_stamp_epoch;
};

static VALUE columnar_node_for(VALUE document, VALUE owner_klass,
                               void *ptr, int kind);
static VALUE doc_klass_for_kind(VALUE document, int kind);
static VALUE nn_prime_children_of(VALUE document, VALUE owner_klass,
                                  void *node, VALUE ver);
static VALUE nn_prime_elements_of(VALUE document, VALUE owner_klass,
                                  void *node, VALUE ver);
static int slot_set_p(VALUE v);
static void mx_prime_node(VALUE node, VALUE mx_context, VALUE mx_adapter);
static int mx_primed_p(VALUE node);
static VALUE mx_node_context(VALUE node);
static VALUE mx_node_adapter(VALUE node);

static void nn_mark(void *p)
{
    struct native_node *n = p;
    if (n->document != Qnil)
        rb_gc_mark(n->document);
    if (n->attr_key != Qnil)
        rb_gc_mark(n->attr_key);
    if (n->attr_val != Qnil)
        rb_gc_mark(n->attr_val);
    if (n->content_val != Qnil)
        rb_gc_mark(n->content_val);
    if (n->name_val != Qnil)
        rb_gc_mark(n->name_val);
    if (n->children_val != Qnil)
        rb_gc_mark(n->children_val);
    if (n->elems_val != Qnil)
        rb_gc_mark(n->elems_val);
    if (n->attrs_val != Qnil)
        rb_gc_mark(n->attrs_val);
    if (n->mx_native != Qnil && n->mx_native != Qfalse)
        rb_gc_mark(n->mx_native);
    if (n->mx_context != Qnil && n->mx_context != Qfalse)
        rb_gc_mark(n->mx_context);
    if (n->mx_adapter != Qnil && n->mx_adapter != Qfalse)
        rb_gc_mark(n->mx_adapter);
    if (n->mx_node_type != Qnil && n->mx_node_type != Qfalse)
        rb_gc_mark(n->mx_node_type);
    if (n->mx_parent != Qnil && n->mx_parent != Qfalse)
        rb_gc_mark(n->mx_parent);
    if (n->mx_stamp != Qnil && n->mx_stamp != Qfalse)
        rb_gc_mark(n->mx_stamp);
    if (n->mx_stamp_gen != Qnil && n->mx_stamp_gen != Qfalse)
        rb_gc_mark(n->mx_stamp_gen);
    if (n->mx_children != Qnil && n->mx_children != Qfalse)
        rb_gc_mark(n->mx_children);
    if (n->mx_children_gen != Qnil && n->mx_children_gen != Qfalse)
        rb_gc_mark(n->mx_children_gen);
    if (n->mx_elems != Qnil && n->mx_elems != Qfalse)
        rb_gc_mark(n->mx_elems);
}

static size_t nn_size(const void *p) { (void)p; return sizeof(struct native_node); }

static const rb_data_type_t nn_type = {
    "Leptris/XML/NativeNode",
    { nn_mark, RUBY_TYPED_DEFAULT_FREE, nn_size, },
    0, 0, RUBY_TYPED_FREE_IMMEDIATELY
};

#ifdef _WIN32
static void *lib_open(const char *path) { return (void *)LoadLibraryA(path); }
static void *lib_sym(void *h, const char *name)
{
    return (void *)GetProcAddress((HMODULE)h, name);
}
#else
static void *lib_open(const char *path) { return dlopen(path, RTLD_NOW); }
static void *lib_sym(void *h, const char *name) { return dlsym(h, name); }
#endif

/* leptris-ruby#572: the engine's capability descriptor (1.9.392+). */
typedef struct {
    unsigned long long caps;
    unsigned descriptor_version;
} rb_caps_t;
typedef rb_caps_t (*capabilities_fn)(void);
static capabilities_fn f_capabilities;

static void resolve_symbols(const char *lib_path)
{
    void *h = lib_open(lib_path);
    if (!h)
        rb_raise(c_runtime_error, "cannot load library %s", lib_path);
    f_elem_name = (elem_name_fn)lib_sym(h, "leptris_element_name");
    f_text_content = (text_content_fn)lib_sym(h, "leptris_text_node_get_content");
    f_attr = (attr_fn)lib_sym(h, "leptris_element_attribute");
    f_children_ex = (children_ex_fn)lib_sym(h, "leptris_node_children_ex");
    f_node_type = (node_type_fn)lib_sym(h, "leptris_node_get_type");
    f_next_sibling = (next_sibling_fn)lib_sym(h, "leptris_node_next_sibling");
    f_prev_sibling = (prev_sibling_fn)lib_sym(h, "leptris_node_previous_sibling");
    f_parent = (parent_fn)lib_sym(h, "leptris_node_parent");
    f_elem_prefix = (elem_prefix_fn)lib_sym(h, "leptris_element_prefix");
    f_elem_ns_count = (ns_count_fn)lib_sym(h, "leptris_element_namespace_count");
    f_elem_ns = (elem_ns_fn)lib_sym(h, "leptris_element_namespace");
    f_ns_decl_prefix = (ns_decl_fn)lib_sym(
        h, "leptris_element_namespace_decl_prefix");
    f_ns_decl_uri = (ns_decl_fn)lib_sym(
        h, "leptris_element_namespace_decl_uri");
    f_xp_count = (xp_count_fn)lib_sym(h, "leptris_xpath_result_count");
    f_xp_nodes_ex = (xp_nodes_ex_fn)lib_sym(h, "leptris_xpath_result_get_nodes_ex");
    f_xp_node_kind = (xp_node_kind_fn)lib_sym(h, "leptris_xpath_result_node_kind");
    f_xp_node_name = (xp_node_name_fn)lib_sym(h, "leptris_xpath_result_node_name");
    f_xp_node_value = (xp_node_value_fn)lib_sym(h, "leptris_xpath_result_node_value");
    f_xp_node_get = (xp_node_get_fn)lib_sym(h, "leptris_xpath_result_get_node");
    f_xp_bool = (xp_bool_fn)lib_sym(h, "leptris_xpath_result_boolean");
    f_xp_num = (xp_num_fn)lib_sym(h, "leptris_xpath_result_number");
    f_xp_str = (xp_str_fn)lib_sym(h, "leptris_xpath_result_string");
    f_doc_root = (doc_root_fn)lib_sym(h, "leptris_document_root");
    f_doc_freeze = (doc_freeze_fn)lib_sym(h, "leptris_document_freeze");
    f_xp_node_owner = (void *(*)(void *, size_t))lib_sym(
        h, "leptris_xpath_result_node_owner");
    f_doc_serialize_xml = (serialize_ext_sized_fn)lib_sym(
        h, "leptris_document_serialize_ext_sized");
    f_elem_serialize_ext_sized = (serialize_ext_sized_fn)lib_sym(
        h, "leptris_element_serialize_ext_sized");
    f_elem_serialize_ext = (serialize_ext_fn)lib_sym(
        h, "leptris_element_serialize_ext");
    f_doc_serialize_html = (doc_serialize_html_fn)lib_sym(
        h, "leptris_document_serialize_html");
    f_elem_serialize = (serialize_into_fn)lib_sym(h, "leptris_element_serialize_into");
    f_attr_first = (attr_first_fn)lib_sym(h, "leptris_element_first_attribute");
    f_attr_next = (attr_next_fn)lib_sym(h, "leptris_attribute_next");
    f_attr_name = (attr_name_fn)lib_sym(h, "leptris_attribute_get_name");
    f_attr_value = (attr_value_fn)lib_sym(h, "leptris_attribute_get_value");
    e_attr_ns_uri = (const char *(*)(void *))lib_sym(h, "leptris_attribute_namespace_uri");
    f_attr_pairs = (attr_pairs_fn)lib_sym(h, "leptris_element_attribute_pairs");
    f_node_line = (node_line_fn)lib_sym(h, "leptris_node_line");
    f_node_offset = (node_offset_fn)lib_sym(h, "leptris_node_byte_offset");
    f_element_text = (element_text_fn)lib_sym(h, "leptris_element_text");
    f_doc_create = (doc_create_fn)lib_sym(h, "leptris_document_create");
    f_elem_create = (elem_create_fn)lib_sym(h, "leptris_element_create");
    /* Single-crossing element construction (libleptris 1.9.237,
     * #1344): NULL in older engine pins; the create path falls
     * back to create + per-pair sets. */
    f_capabilities = (capabilities_fn)lib_sym(h, "leptris_capabilities");
    f_elem_new_with_attrs =
        (elem_new_attrs_fn)lib_sym(h, "leptris_element_new_with_attributes");
    f_text_create = (text_create_fn)lib_sym(h, "leptris_text_node_create");
    f_create_child = (create_child_fn)lib_sym(h, "leptris_element_create_child");
    f_append_child = (append_child_fn)lib_sym(h, "leptris_element_append_child");
    f_append_child_installed = (append_child_installed_fn)lib_sym(
        h, "leptris_element_add_child_addr_installed");
    f_prepend_child = (append_child_fn)lib_sym(h, "leptris_element_prepend_child");
    f_insert_after = (append_child_fn)lib_sym(h, "leptris_element_insert_after");
    f_insert_before = (append_child_fn)lib_sym(h, "leptris_element_insert_before");
    f_set_attr = (set_attr_fn)lib_sym(h, "leptris_element_set_attribute");
    /* Engine single-crossing construction (leptris#1344, 1.9.236+):
     * optional; absent engines use the create_child + set_attr
     * loop, which is still one Ruby->C crossing. */
    f_elem_new_with_attrs =
        (elem_new_attrs_fn)lib_sym(h, "leptris_element_new_with_attributes");
    f_xp_type = (xp_type_fn)lib_sym(h, "leptris_xpath_result_type");
    f_xp_free = (xp_free_fn)lib_sym(h, "leptris_xpath_result_free");
    f_first_child = (first_child_fn)lib_sym(h, "leptris_node_first_child");
    f_comment_content = (node_str_fn)lib_sym(h, "leptris_comment_node_get_content");
    f_cdata_content = (node_str_fn)lib_sym(h, "leptris_cdata_node_get_content");
    f_pi_target = (node_str_fn)lib_sym(h, "leptris_pi_node_get_target");
    f_pi_data = (node_str_fn)lib_sym(h, "leptris_pi_node_get_data");
    f_elem_set_name = (set_str_fn)lib_sym(h, "leptris_element_set_name");
    f_elem_set_text = (set_str_fn)lib_sym(h, "leptris_element_set_text");
    f_text_set_content = (set_str_fn)lib_sym(h, "leptris_text_node_set_content");
    f_node_unlink = (node_unlink_fn)lib_sym(h, "leptris_node_unlink");
    f_node_traverse = (traverse_fn)lib_sym(h, "leptris_node_traverse");
    f_node_visit = (visit_fn)lib_sym(h, "leptris_node_visit");
    /* Entering-only visit (leptris#1332): one callback per node —
     * optional; absent engines keep the two-event visit. */
    f_node_visit_entering =
        (visit_fn)lib_sym(h, "leptris_node_visit_entering");
    f_free_str = (free_str_fn)lib_sym(h, "leptris_free_string");
    f_node_xpath = (node_xpath_fn)lib_sym(h, "leptris_node_get_xpath");
    f_elem_copy = (elem_copy_fn)lib_sym(h, "leptris_element_copy");
    f_parse_str = (parse_str_fn)lib_sym(h, "leptris_parse_string");
    f_parse_str_ex = (parse_str_ex_fn)lib_sym(h, "leptris_parse_string_ex");
    f_parse_frag = (parse_frag_fn)lib_sym(h, "leptris_parse_fragment");
    f_last_err = (last_err_fn)lib_sym(h, "leptris_last_error");
    f_status_str = (status_str_fn)lib_sym(h, "leptris_status_string");
    f_set_root = (set_root_fn)lib_sym(h, "leptris_document_set_root");
    f_doc_free = (doc_free_fn)lib_sym(h, "leptris_document_free");
    f_doc_unabsorb =
        (doc_unabsorb_fn)lib_sym(h, "leptris_document_unabsorb");
    /* Batch construction (leptris#2609): optional — NULL on older
     * engines; the Native.build_* methods raise a clear error. */
    f_build_subtree_packed = (build_subtree_packed_fn)lib_sym(h, "leptris_build_subtree_packed");
    f_document_build_packed = (document_build_packed_fn)lib_sym(h, "leptris_document_build_packed");
    f_build_subtree = (build_subtree_fn)lib_sym(h, "leptris_build_subtree");
    f_document_build = (document_build_fn)lib_sym(h, "leptris_document_build");
    f_build_abi_version = (uint32_t (*)(void))lib_sym(h, "leptris_build_abi_version");
    f_build_row_struct_size = (size_t (*)(void))lib_sym(h, "leptris_build_row_struct_size");
    f_build_attr_struct_size = (size_t (*)(void))lib_sym(h, "leptris_build_attr_struct_size");
    f_build_options_struct_size = (size_t (*)(void))lib_sym(h, "leptris_build_options_struct_size");
    f_sax_parse = (sax_parse_fn)lib_sym(h, "leptris_sax_parse");
    f_sax_create = (sax_create_fn)lib_sym(h, "leptris_sax_parser_create");
    f_sax_feed = (sax_feed_fn)lib_sym(h, "leptris_sax_parser_feed");
    f_sax_pfree = (sax_pfree_fn)lib_sym(h, "leptris_sax_parser_free");
    f_sax_set_flags =
        (sax_flags_fn)lib_sym(h, "leptris_sax_parser_set_skip_flags");
    if (!f_elem_name || !f_text_content || !f_attr ||
        !f_children_ex || !f_node_type || !f_next_sibling || !f_parent ||
        !f_element_text || !f_doc_create || !f_elem_create || !f_text_create ||
        !f_create_child || !f_append_child || !f_prepend_child ||
        !f_insert_after || !f_insert_before || !f_set_attr || !f_set_root ||
        !f_xp_type || !f_xp_free || !f_first_child ||
        !f_comment_content || !f_cdata_content || !f_pi_target ||
        !f_pi_data || !f_elem_set_name || !f_elem_set_text ||
        !f_text_set_content || !f_node_unlink ||
        !f_node_traverse || !f_node_visit || !f_free_str ||
        !f_node_xpath || !f_elem_copy || !f_parse_str ||
        !f_parse_frag || !f_parse_str_ex || !f_last_err || !f_status_str ||
        !f_doc_free || !f_sax_parse || !f_sax_create || !f_sax_feed ||
        !f_sax_pfree || !f_sax_set_flags ||
        !f_elem_prefix || !f_xp_count || !f_xp_nodes_ex ||
        !f_xp_node_kind || !f_xp_node_name || !f_xp_node_value ||
        !f_doc_serialize_xml || !f_elem_serialize || !f_attr_first ||
        !f_elem_ns_count || !f_elem_ns ||
        !f_attr_next || !f_attr_name || !f_attr_value ||
        !f_node_line || !f_node_offset ||
        !f_prev_sibling || !f_doc_root || !f_doc_freeze ||
        !f_ns_decl_prefix || !f_ns_decl_uri || !f_xp_node_get ||
        !f_xp_bool || !f_xp_num || !f_xp_str ||
        !f_elem_serialize_ext_sized || !f_elem_serialize_ext ||
        !f_doc_serialize_html)
        rb_raise(c_runtime_error, "libleptris symbols missing");
}

static VALUE nn_name(VALUE self)
{
    struct native_node *n;
    const char *s;
    VALUE doc, ver;

    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    /* Walk-memo hit (leptris-ruby#530): a repeat name read is two
     * struct reads and a Fixnum compare — the subtree prime fills
     * this slot ahead of the walk, so walked names never recompute
     * (or re-intern) until the next mutation. */
    doc = n->document;
    if (doc != Qnil) {
        ver = rb_ivar_get(doc, id_iv_version);
        if (n->name_ver == ver)
            return n->name_val;
    }
    s = f_elem_name(n->ptr);
    /* Interned (shared, frozen) fstring: element names repeat
     * massively across a document — one RString per distinct name
     * per process instead of one per read (lutaml/moxml#249:
     * ~18% of consumer materialize allocations were fresh name
     * strings). Names are identifiers; nothing downstream mutates
     * them in place (renames mint new strings). */
    VALUE name = s ? rb_enc_interned_str(s, strlen(s), rb_utf8_encoding())
                   : Qnil;
    if (doc != Qnil) {
        n->name_val = name;
        n->name_ver = ver;
    }
    return name;
}

static VALUE nn_content(VALUE self)
{
    struct native_node *n;
    const char *s;
    VALUE doc, cached;

    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    /* Version-stamped content memo (the binding Document's
     * mutation version — the same invalidation discipline as
     * binding memos, ADR 0003): repeat reads are two struct
     * reads and a pointer compare. nil results never cache
     * (empty elements recompute — rare in hot walks). */
    doc = n->document;
    if (doc != Qnil && n->content_ver != Qnil &&
        n->content_ver == rb_ivar_get(doc, id_iv_version))
        return n->content_val;
    /* every kind through its own accessor (#344): elements
     * aggregate, text/comment/CDATA/PI carry their payload
     * directly; unknown kinds answer nil. */
    switch (f_node_type(n->ptr)) {
    case WS_NODE_ELEMENT: s = f_element_text(n->ptr);   break;
    case WS_NODE_TEXT:    s = f_text_content(n->ptr);   break;
    case WS_NODE_COMMENT: s = f_comment_content(n->ptr); break;
    case WS_NODE_CDATA:   s = f_cdata_content(n->ptr);  break;
    case WS_NODE_PI:      s = f_pi_data(n->ptr);        break;
    default:              s = NULL;                     break;
    }
    cached = s ? rb_utf8_str_new_cstr(s) : Qnil;
    if (doc != Qnil && cached != Qnil) {
        n->content_val = cached;
        n->content_ver = rb_ivar_get(doc, id_iv_version);
    }
    return cached;
}

static VALUE nf_fast_attribute2(VALUE self, VALUE addr, VALUE name)
{
    const char *s;
    void *node = (void *)(uintptr_t)NUM2ULL(addr);

    (void)self;
    /* leptris#1712: non-element handles must not reach the attr
     * chain (same dangling-overlay shape as nn_attributes). */
    if (f_node_type(node) != WS_NODE_ELEMENT)
        return Qnil;
    s = f_attr(node, RSTRING_PTR(StringValue(name)));
    return s ? rb_utf8_str_new_cstr(s) : Qnil;
}

/* 07 (#204 ask 1): StringValueCStr runs a memchr over the name
 * checking for embedded NULs — attribute names cannot contain
 * NULs, so StringValue + RSTRING_PTR skips the scan. */
static VALUE nn_attribute(VALUE self, VALUE name)
{
    struct native_node *n;
    VALUE doc, cache, v;
    const char *s;

    /* String-normalized once, used as both the C argument and the
     * cache key. */
    if (!RB_TYPE_P(name, T_STRING))
        name = rb_obj_as_string(name);
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    doc = n->document;
    /* leptris#1712: non-element handles must not reach the attr
     * chain (same dangling-overlay shape as nn_attributes). */
    if (f_node_type(n->ptr) != WS_NODE_ELEMENT)
        return Qnil;
    /* Single-slot memo first: the last-queried name by VALUE
     * (callers may mint a fresh String per call) against the same
     * version. Then the hash memo for other repeat names; both
     * stamp with the document version, so any mutation through
     * either surface drops them. Absent names never cache (no
     * negative-cache staleness). */
    if (doc != Qnil && n->attr_ver == rb_ivar_get(doc, id_iv_version) &&
        n->attr_key != Qnil && rb_str_equal(n->attr_key, name))
        return n->attr_val;
    cache = Qnil;
    if (doc != Qnil) {
        cache = rb_ivar_get(self, id_iv_nn_attrs);
        if (cache != Qnil &&
            rb_ivar_get(self, id_iv_nn_attrs_ver) ==
                rb_ivar_get(doc, id_iv_version)) {
            v = rb_hash_aref(cache, name);
            if (v != Qnil) {
                n->attr_key = name;
                n->attr_val = v;
                n->attr_ver = rb_ivar_get(doc, id_iv_version);
                return v;
            }
        }
    }
    s = f_attr(n->ptr, RSTRING_PTR(name));
    v = s ? rb_utf8_str_new_cstr(s) : Qnil;
    if (doc != Qnil && v != Qnil) {
        if (cache == Qnil)
            cache = rb_hash_new();
        rb_hash_aset(cache, name, v);
        rb_ivar_set(self, id_iv_nn_attrs, cache);
        rb_ivar_set(self, id_iv_nn_attrs_ver,
                    rb_ivar_get(doc, id_iv_version));
        n->attr_key = name;
        n->attr_val = v;
        n->attr_ver = rb_ivar_get(doc, id_iv_version);
    }
    return v;
}

static VALUE nn_allocate(VALUE klass)
{
    struct native_node *n;
    return TypedData_Make_Struct(klass, struct native_node, &nn_type, n);
}

/* Klass-propagating reads (#246): a consumer subclass installed a
 * per-kind child-klass map; reads mint that class so the child
 * arrives already being the consumer's wrapper. Map-less callers
 * (the base class) keep today's base mint. */
static VALUE klass_for_kind(VALUE owner_klass, int kind)
{
    VALUE map = rb_attr_get(owner_klass, id_child_klasses);
    VALUE k;
    if (NIL_P(map))
        return c_native_node;
    k = rb_ary_entry(map, (long)kind);
    return RB_TYPE_P(k, T_CLASS) ? k : c_native_node;
}

static VALUE nn_install_child_klasses(VALUE self, VALUE map)
{
    long i, len;
    Check_Type(map, T_ARRAY);
    len = RARRAY_LEN(map);
    if (len > 5)
        rb_raise(c_arg_error,
                 "child klasses: Array of classes/nil indexed by "
                 "node kind (element, text, comment, cdata, pi)");
    for (i = 0; i < len; i++) {
        VALUE k = rb_ary_entry(map, i);
        if (!NIL_P(k) &&
            !(RB_TYPE_P(k, T_CLASS) &&
              RTEST(rb_class_inherited_p(k, c_native_node))))
            rb_raise(c_type_error,
                     "child klasses entries must be nil or a "
                     "Leptris::XML::NativeNode subclass");
    }
    /* The map lives as a CLASS ivar, and a non-main Ractor may only
     * read shareable class ivars — an unfrozen Array raises
     * Ractor::IsolationError there. Store a frozen copy: the entries
     * are classes (shareable) and a frozen Array of them is
     * shareable, so workers can read the map. */
    rb_ivar_set(self, id_child_klasses, rb_obj_freeze(rb_ary_dup(map)));
    return self;
}

/* Bulk children: one native pass; cache check/store inline; the
 * document's wrapper_cache (a Ruby Hash keyed by address) provides
 * identity for nodes seen through other paths. */
/* Two-call children fetch (#202): children_ex copies
 * min(total, cap); a saturated fill means the list may be longer —
 * query the true count (buf NULL) and refetch grown. */
static int fetch_children_two_call(void *node, void ***buf_out,
                                   int **kinds_out)
{
    size_t cap = 512;
    void *b = ruby_xmalloc(cap * sizeof(void *));
    int *k = ruby_xmalloc((int)cap * sizeof(int));
    size_t count = f_children_ex(node, b, k, cap);
    if (count == cap) {
        size_t total = f_children_ex(node, NULL, NULL, 0);
        if (total > cap) {
            ruby_xfree(b);
            ruby_xfree(k);
            cap = total;
            b = ruby_xmalloc(cap * sizeof(void *));
            k = ruby_xmalloc((int)cap * sizeof(int));
            count = f_children_ex(node, b, k, cap);
        }
    }
    *buf_out = b;
    *kinds_out = k;
    return (int)count;
}

static VALUE nn_children(VALUE self)
{
    struct native_node *n;
    void **buf;
    int *kinds;
    int count, i;
    VALUE cache, out, owner_klass, doc, ver;

    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    /* Walk-memo hit (leptris-ruby#530): the subtree prime (or an
     * earlier read) filled this node's list against the current
     * mutation version — serve it, engine walk skipped. */
    doc = n->document;
    if (doc != Qnil) {
        ver = rb_ivar_get(doc, id_iv_version);
        if (n->children_ver == ver)
            return n->children_val;
        /* Registered-consumer documents (#340 doc-klass map = the
         * moxml mint registration) walk whole subtrees top-down:
         * the FIRST cold children_read trades itself for ONE
         * subtree crossing that fills every node's name + children
         * memo (walk_columnar machinery, native-cache identity —
         * the primed wrappers ARE the answers later reads give).
         * Unregistered documents keep the per-node fetch; both
         * paths memo-store below. */
        if (!NIL_P(doc_klass_for_kind(doc, NT_ELEMENT))) {
            out = nn_prime_children_of(doc, rb_obj_class(self), n->ptr,
                                       ver);
            n->children_val = out;
            n->children_ver = ver;
            return out;
        }
    }
    count = fetch_children_two_call(n->ptr, &buf, &kinds);
    if (count <= 0) {
        ruby_xfree(buf);
        ruby_xfree(kinds);
        out = rb_ary_new2(0);
        if (doc != Qnil) {
            n->children_val = out;
            n->children_ver = ver;
        }
        return out;
    }

    cache = native_cache_of(n->document);
    out = rb_ary_new2(count);
    owner_klass = rb_obj_class(self);
    for (i = 0; i < count; i++) {
        uint64_t addr = (uint64_t)(uintptr_t)buf[i];
        VALUE key = ULL2NUM(addr);
        VALUE child = rb_hash_aref(cache, key);
        if (NIL_P(child)) {
            struct native_node *cn;
            child = nn_allocate(klass_for_kind(owner_klass, kinds[i]));
            TypedData_Get_Struct(child, struct native_node, &nn_type, cn);
            cn->ptr = buf[i];
            cn->document = n->document;
            rb_hash_aset(cache, key, child);
        }
        rb_ary_push(out, child);
    }
    ruby_xfree(buf);
    ruby_xfree(kinds);
    if (doc != Qnil) {
        n->children_val = out;
        n->children_ver = ver;
    }
    return out;
}

static VALUE nn_type_sym(VALUE self)
{
    struct native_node *n;
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    switch (f_node_type(n->ptr)) {
    case 0: return ID2SYM(rb_intern("element"));
    case 1: return ID2SYM(rb_intern("text"));
    case 2: return ID2SYM(rb_intern("comment"));
    case 3: return ID2SYM(rb_intern("cdata"));
    case 4: return ID2SYM(rb_intern("pi"));
    default: return ID2SYM(rb_intern("node"));
    }
}

/* Element-kind probe for memoized children rows (leptris-ruby#2608):
 * a children memo entry is one of our NativeNode wrappers (a consumer
 * subclass still carries the nn_type TypedData); anything else is not
 * an element. */
static int nn_row_element_p(VALUE row)
{
    struct native_node *cn;

    if (!rb_typeddata_is_kind_of(row, &nn_type))
        return 0;
    TypedData_Get_Struct(row, struct native_node, &nn_type, cn);
    return f_node_type(cn->ptr) == NT_ELEMENT;
}

/* Element-only view of a children array (leptris-ruby#2608): returns
 * the array itself when every child is an element (sharing the
 * children memo, read-only like children_val), else a fresh array
 * carrying only the element rows. */
static VALUE nn_filter_element_rows(VALUE rows)
{
    long i, j, len = RARRAY_LEN(rows);
    VALUE out = Qnil;

    for (i = 0; i < len; i++) {
        VALUE row = rb_ary_entry(rows, i);
        int elem = nn_row_element_p(row);
        if (out == Qnil) {
            if (elem)
                continue;
            out = rb_ary_new_capa(len);
            for (j = 0; j < i; j++)
                rb_ary_push(out, rb_ary_entry(rows, j));
        } else if (elem) {
            rb_ary_push(out, row);
        }
    }
    return out == Qnil ? rows : out;
}

/* Bulk children filtered to elements — the walk shape consumers
 * actually iterate (#185's element_children parity).
 *
 * leptris-ruby#2608: version memo. The element-only list is stamped
 * with the document's mutation version exactly like children_val, so
 * repeat reads on an unchanged document serve the same (read-only)
 * array with no engine crossing and no re-filter. On a memo miss:
 *  - an already-warm children memo (children_read ran first) is
 *    filtered in place;
 *  - a registered consumer document primes the subtree once through
 *    the element-only prime (nn_prime_elements_of), filling every
 *    element's memo in a single traversal and minting only element
 *    wrappers;
 *  - any other document takes the per-node fetch, filtering kinds
 *    before wrapping so non-element children never mint a wrapper. */
static VALUE nn_element_children(VALUE self)
{
    struct native_node *n;
    void **buf;
    int *kinds;
    int count, i;
    VALUE cache, out, child_klass, doc, ver;

    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    doc = n->document;
    ver = Qnil;
    if (doc != Qnil) {
        ver = rb_ivar_get(doc, id_iv_version);
        if (n->elems_ver == ver && slot_set_p(n->elems_val))
            return n->elems_val;
        if (n->children_ver == ver) {
            VALUE rows = nn_children(self);
            if (RB_TYPE_P(rows, T_ARRAY)) {
                out = nn_filter_element_rows(rows);
                n->elems_val = out;
                n->elems_ver = ver;
                return out;
            }
        }
        if (!NIL_P(doc_klass_for_kind(doc, NT_ELEMENT))) {
            out = nn_prime_elements_of(doc, rb_obj_class(self), n->ptr, ver);
            n->elems_val = out;
            n->elems_ver = ver;
            return out;
        }
    }
    count = fetch_children_two_call(n->ptr, &buf, &kinds);
    if (count <= 0) {
        ruby_xfree(buf);
        ruby_xfree(kinds);
        out = rb_ary_new2(0);
        if (doc != Qnil) {
            n->elems_val = out;
            n->elems_ver = ver;
        }
        return out;
    }

    cache = native_cache_of(doc);
    out = rb_ary_new();
    child_klass = klass_for_kind(rb_obj_class(self), NT_ELEMENT);
    for (i = 0; i < count; i++) {
        if (kinds[i] != NT_ELEMENT)
            continue;
        VALUE key = ULL2NUM((uint64_t)(uintptr_t)buf[i]);
        VALUE child = rb_hash_aref(cache, key);
        if (NIL_P(child)) {
            struct native_node *cn;
            child = nn_allocate(child_klass);
            TypedData_Get_Struct(child, struct native_node, &nn_type, cn);
            cn->ptr = buf[i];
            cn->document = doc;
            rb_hash_aset(cache, key, child);
        }
        rb_ary_push(out, child);
    }
    ruby_xfree(buf);
    ruby_xfree(kinds);
    if (doc != Qnil) {
        n->elems_val = out;
        n->elems_ver = ver;
    }
    return out;
}

static VALUE wrap_cached(VALUE owner_klass, struct native_node *owner,
                         void *ptr)
{
    VALUE cache, key, node;
    struct native_node *n;

    cache = native_cache_of(owner->document);
    key = ULL2NUM((uint64_t)(uintptr_t)ptr);
    node = rb_hash_aref(cache, key);
    if (!NIL_P(node))
        return node;
    node = nn_allocate(klass_for_kind(owner_klass, f_node_type(ptr)));
    TypedData_Get_Struct(node, struct native_node, &nn_type, n);
    n->ptr = ptr;
    n->document = owner->document;
    rb_hash_aset(cache, key, node);
    return node;
}

static VALUE nn_next_sibling(VALUE self)
{
    struct native_node *n;
    void *sib;
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    sib = f_next_sibling(n->ptr);
    return sib ? wrap_cached(rb_obj_class(self), n, sib) : Qnil;
}

static VALUE nn_parent(VALUE self)
{
    struct native_node *n;
    void *par;
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    par = f_parent(n->ptr);
    return par ? wrap_cached(rb_obj_class(self), n, par) : Qnil;
}

/* Wrap a freshly-created C node as a NativeNode and register it
 * in the document's identity cache. */
static VALUE wrap_new(VALUE document, void *ptr)
{
    struct native_node *n;
    VALUE node, cache, key;

    node = nn_allocate(c_native_node);
    TypedData_Get_Struct(node, struct native_node, &nn_type, n);
    n->ptr = ptr;
    n->document = document;
    cache = native_cache_of(document);
    key = ULL2NUM((uint64_t)(uintptr_t)ptr);
    rb_hash_aset(cache, key, node);
    return node;
}

/* Document address from the binding Document's @c_address ivar
 * (nil once freed) — one ivar read, no method dispatch. */
static void *doc_ptr_of(VALUE document)
{
    VALUE addr = rb_ivar_get(document, id_iv_c_address);
    if (NIL_P(addr))
        rb_raise(c_runtime_error, "document has been freed");
    return (void *)(uintptr_t)NUM2ULL(addr);
}

/* Per-document identity caches. Both are lazily allocated on the
 * Ruby side (@x ||= {}), so replicate that here: ivar read, create
 * and store when unset. */
/* #340: per-document wrapper-klass registration. The ivar holds an
 * Array of classes/nil indexed by node kind (the same shape
 * install_child_klasses uses at the klass level). When an entry is
 * set, the walk cache AND the create faces mint that klass
 * (NativeNode subclass, TypedData path) instead of the binding
 * wrapper classes — consumers receive their own contract-carrying
 * nodes straight from C, and their re-wrap drops out. */
static ID id_iv_doc_klass_map;

static VALUE doc_klass_for_kind(VALUE document, int kind)
{
    VALUE map = rb_ivar_get(document, id_iv_doc_klass_map);
    VALUE k;
    if (NIL_P(map)) return Qnil;
    k = rb_ary_entry(map, (long)kind);
    return RB_TYPE_P(k, T_CLASS) ? k : Qnil;
}

static VALUE mint_consumer_node(VALUE klass, VALUE document, void *ptr)
{
    struct native_node *n;
    VALUE node =
        TypedData_Make_Struct(klass, struct native_node, &nn_type, n);
    n->ptr = ptr;
    n->document = document;
    rb_hash_aset(native_cache_of(document),
                 ULL2NUM((uint64_t)(uintptr_t)ptr), node);
    return node;
}

static VALUE nf_register_doc_klasses(VALUE self, VALUE document, VALUE map)
{
    long i, len;
    (void)self;
    resolve_binding_classes();
    Check_Type(map, T_ARRAY);
    len = RARRAY_LEN(map);
    if (len > 5)
        rb_raise(c_arg_error,
                 "wrapper klasses: Array of classes/nil indexed by "
                 "node kind (element, text, comment, cdata, pi)");
    for (i = 0; i < len; i++) {
        VALUE k = rb_ary_entry(map, i);
        if (!NIL_P(k) &&
            !(RB_TYPE_P(k, T_CLASS) &&
              RTEST(rb_class_inherited_p(k, c_native_node))))
            rb_raise(c_type_error,
                     "wrapper klasses entries must be nil or a "
                     "Leptris::XML::NativeNode subclass");
    }
    rb_ivar_set(document, id_iv_doc_klass_map, map);
    return document;
}

static VALUE native_cache_of(VALUE document)
{
    VALUE cache = rb_ivar_get(document, id_iv_native_cache);
    if (NIL_P(cache)) {
        cache = rb_hash_new();
        rb_ivar_set(document, id_iv_native_cache, cache);
    }
    return cache;
}

/* #603 ask 2: the token lane. A SECOND address-keyed cache on the
 * document holding frozen [addr, kind] pairs — identity views with
 * no NativeNode TypedData, no klass injection, no wrapper
 * lifecycle. Tokens key on the same raw addr Integers the native
 * cache uses, so a token and a native for one address are two
 * views of one identity (equality by address); a consumer holds
 * tokens across calls and resolves reads through the address-keyed
 * faces. Lifecycle matches native_cache: the hash lives on the
 * document and dies with it. */
static VALUE token_cache_of(VALUE document)
{
    VALUE cache = rb_ivar_get(document, id_iv_token_cache);
    if (NIL_P(cache)) {
        cache = rb_hash_new();
        rb_ivar_set(document, id_iv_token_cache, cache);
    }
    return cache;
}

static VALUE token_for(VALUE cache, uint64_t addr, int kind)
{
    VALUE key = ULL2NUM(addr);
    VALUE tok = rb_hash_aref(cache, key);
    if (NIL_P(tok)) {
        tok = rb_ary_new3(2, key, INT2NUM(kind));
        rb_obj_freeze(tok);
        rb_hash_aset(cache, key, tok);
    }
    return tok;
}

/* The walk_addresses walk minus the names column — same preorder,
 * same kind classification, no name materialization. */
static void tokens_walk_impl(void *node, VALUE addrs, VALUE kinds)
{
    int kind = f_node_type(node);
    void *c;

    if (kind == WS_NODE_ELEMENT) {
        rb_ary_push(addrs, ULL2NUM((uint64_t)(uintptr_t)node));
        rb_ary_push(kinds, INT2NUM(kind));
        for (c = f_first_child(node); c; c = f_next_sibling(c)) {
            tokens_walk_impl(c, addrs, kinds);
        }
    } else if (kind == WS_NODE_TEXT || kind == WS_NODE_COMMENT ||
               kind == WS_NODE_CDATA || kind == WS_NODE_PI) {
        rb_ary_push(addrs, ULL2NUM((uint64_t)(uintptr_t)node));
        rb_ary_push(kinds, INT2NUM(kind));
    } else if (kind == WS_NODE_DOCTYPE || kind == 9 /* DOCUMENT */) {
        for (c = f_first_child(node); c; c = f_next_sibling(c)) {
            tokens_walk_impl(c, addrs, kinds);
        }
    }
}

/* ONE C-side walk returning [addrs, kinds, tokens]: the token-lane
 * entry for the moxml consumer — no per-parent children_addrs
 * crossing, no TypedData mint, identity held across calls through
 * the token cache. */
static VALUE nf_children_tokens(VALUE self, VALUE root)
{
    struct native_node *n;
    VALUE addrs, kinds, tokens, cache;
    long i;
    (void)self;
    TypedData_Get_Struct(root, struct native_node, &nn_type, n);
    addrs = rb_ary_new();
    kinds = rb_ary_new();
    tokens_walk_impl(n->ptr, addrs, kinds);
    tokens = rb_ary_new();
    cache = token_cache_of(n->document);
    for (i = 0; i < RARRAY_LEN(addrs); i++) {
        uint64_t addr = NUM2ULL(rb_ary_entry(addrs, i));
        int kind = NUM2INT(rb_ary_entry(kinds, i));
        rb_ary_push(tokens, token_for(cache, addr, kind));
    }
    return rb_ary_new3(3, addrs, kinds, tokens);
}

static VALUE binding_cache_of(VALUE document)
{
    VALUE cache = rb_ivar_get(document, id_iv_binding_cache);
    if (NIL_P(cache)) {
        cache = rb_hash_new();
        rb_ivar_set(document, id_iv_binding_cache, cache);
    }
    return cache;
}


/* TODO.perf/08 (#204 ask 2): native mutations must advance the
 * binding Document's mutation version so binding memos invalidate
 * exactly as they do through the FFI write path — and respect the
 * readonly gate. Two ivar reads per mutation (the version is
 * always a Fixnum, readonly is Qfalse/Qtrue). */
static VALUE c_readonly_error;

static void document_advance_version(VALUE document)
{
    if (rb_ivar_get(document, id_iv_readonly) == Qtrue)
        rb_raise(c_readonly_error,
                 "document is readonly — native mutation attempted");
    rb_ivar_set(document, id_iv_version,
                LONG2FIX(FIX2LONG(rb_ivar_get(document, id_iv_version)) + 1));
}

static VALUE nf_ns_lift_needed(VALUE self, VALUE addr)
{
    void *node = (void *)(uintptr_t)NUM2ULL(addr);
    const char *uri;
    (void)self;
    /* Exact semantics in two C calls: an element with NO resolved
     * namespace and NO own declarations cannot lose anything in a
     * move — bare name, no prefix binding, no default-ns
     * dependency, nothing to prune. Everything else takes the full
     * lift path (carries in-scope declarations, prunes redundant
     * own ones). */
    if (f_elem_ns_count(node) > 0)
        return Qtrue;
    uri = f_elem_ns(node);
    return (uri && *uri) ? Qtrue : Qfalse;
}

/* ---- C-bound append (TODO.perf/08-09, #204 ask 3) --------------
 * One dispatch for the common programmatic-build adoption: the
 * readonly + liveness gates, the provable no-op namespace-lift
 * predicate, the version bump, and the engine append. Returns
 * the engine status int; Qnil means the child DOES need the
 * namespace lift — the caller falls back to the Ruby path. */
static VALUE nf_append_binding_child(VALUE self, VALUE document,
                                     VALUE parent_addr, VALUE child_addr)
{
    void *parent, *child;
    const char *uri;
    int st;

    (void)self;
    resolve_binding_classes();
    if (NIL_P(rb_ivar_get(document, id_iv_c_address)))
        rb_raise(c_use_after_free_error,
                 "owning document has been freed");
    if (rb_ivar_get(document, id_iv_readonly) == Qtrue)
        rb_raise(c_readonly_error,
                 "document is readonly — mutation attempted");
    parent = (void *)(uintptr_t)NUM2ULL(parent_addr);
    child = (void *)(uintptr_t)NUM2ULL(child_addr);
    /* Same provable no-op as Element.skip_adoption_lift?: an
     * element with no resolved namespace and no own declarations
     * cannot lose anything in a move; non-elements can never need
     * a lift. */
    if (f_node_type(child) == NT_ELEMENT) {
        if (f_elem_ns_count(child) > 0)
            return Qnil;
        uri = f_elem_ns(child);
        if (uri && *uri)
            return Qnil;
    }
    /* Bump before the call, mirroring ensure_writable!: a failed
     * mutation merely discards memos. */
    rb_ivar_set(document, id_iv_version,
                LONG2FIX(FIX2LONG(rb_ivar_get(document, id_iv_version)) + 1));
    /* leptris#1636: cross-pool children are adopted by COPY inside
     * the engine — return the INSTALLED address so the caller can
     * rebase its wrapper. 0 means the move was by reference; the
     * argument address stays valid. The twin reads element-form
     * fields on the child (get_document misreads non-element
     * structs), so text/comment/PI children keep the legacy face. */
    if (f_append_child_installed &&
        f_node_type(child) == NT_ELEMENT) {
        void *installed = NULL;
        st = f_append_child_installed(parent, child, &installed);
        check_status_c(st);
        return ULL2NUM((unsigned long long)(uintptr_t)installed);
    }
    st = f_append_child(parent, child);
    check_status_c(st);
    return ULL2NUM(0);
}

/* Batch append (leptris-ruby#366): one crossing for N children.
 * Same gates and provable no-op lift predicate as
 * nf_append_binding_child; ONE version bump covers the batch (a
 * failed mutation discards memos either way). Children are passed
 * as pre-flattened element ADDRESSES (Integer) — the Ruby side
 * keeps the node objects for the cross-document invalidation
 * sweep, which is pure Ruby and needs no crossing.
 *
 * Returns the index of the first child that needs the Ruby-side
 * namespace-lift path (source order preserved: the caller runs
 * the full per-child path from there); n when every child was
 * appended. Status failures raise at the failing child — earlier
 * appends stay appended, exactly like the per-child face. */
static VALUE nf_append_binding_children(VALUE self, VALUE document,
                                        VALUE parent_addr, VALUE addrs)
{
    void *parent;
    const char *uri;
    long i, n;
    int st;

    (void)self;
    resolve_binding_classes();
    if (NIL_P(rb_ivar_get(document, id_iv_c_address)))
        rb_raise(c_use_after_free_error,
                 "owning document has been freed");
    if (rb_ivar_get(document, id_iv_readonly) == Qtrue)
        rb_raise(c_readonly_error,
                 "document is readonly — mutation attempted");
    Check_Type(addrs, T_ARRAY);
    parent = (void *)(uintptr_t)NUM2ULL(parent_addr);
    n = RARRAY_LEN(addrs);
    rb_ivar_set(document, id_iv_version,
                LONG2FIX(FIX2LONG(rb_ivar_get(document, id_iv_version)) + 1));
    for (i = 0; i < n; i++) {
        void *child = (void *)(uintptr_t)NUM2ULL(RARRAY_AREF(addrs, i));
        if (f_node_type(child) == NT_ELEMENT) {
            if (f_elem_ns_count(child) > 0)
                return LONG2NUM(i);
            uri = f_elem_ns(child);
            if (uri && *uri)
                return LONG2NUM(i);
        }
        st = f_append_child(parent, child);
        check_status_c(st);
    }
    return LONG2NUM(n);
}
/* C-bound set_attribute (TODO.perf/11, #204 gap row 0.25x): the
 * gates, the version bump (which drops the version-stamped
 * attribute memos on both surfaces), and the engine write in one
 * dispatch. */
static VALUE nf_set_binding_attribute(VALUE self, VALUE document,
                                      VALUE addr, VALUE name, VALUE value)
{
    void *node;
    int st;

    (void)self;
    resolve_binding_classes();
    if (NIL_P(rb_ivar_get(document, id_iv_c_address)))
        rb_raise(c_use_after_free_error,
                 "owning document has been freed");
    if (rb_ivar_get(document, id_iv_readonly) == Qtrue)
        rb_raise(c_readonly_error,
                 "document is readonly — mutation attempted");
    node = (void *)(uintptr_t)NUM2ULL(addr);
    rb_ivar_set(document, id_iv_version,
                LONG2FIX(FIX2LONG(rb_ivar_get(document, id_iv_version)) + 1));
    /* Attribute names cannot contain NULs (StringValueCStr's
     * memchr is a wasted scan); VALUES keep the scan so an
     * embedded-NUL value raises rather than truncates. */
    st = f_set_attr(node, RSTRING_PTR(StringValue(name)),
                    StringValueCStr(value));
    check_status_c(st);
    return Qtrue;
}

/* C-bound value mutations (TODO.perf/23): the same gates + bump
 * + engine write shape as set_binding_attribute. */
static VALUE nf_set_binding_name(VALUE self, VALUE document,
                                 VALUE addr, VALUE name)
{
    void *node;
    int st;

    (void)self;
    resolve_binding_classes();
    if (NIL_P(rb_ivar_get(document, id_iv_c_address)))
        rb_raise(c_use_after_free_error,
                 "owning document has been freed");
    if (rb_ivar_get(document, id_iv_readonly) == Qtrue)
        rb_raise(c_readonly_error,
                 "document is readonly — mutation attempted");
    node = (void *)(uintptr_t)NUM2ULL(addr);
    rb_ivar_set(document, id_iv_version,
                LONG2FIX(FIX2LONG(rb_ivar_get(document, id_iv_version)) + 1));
    st = f_elem_set_name(node, StringValueCStr(name));
    check_status_c(st);
    return Qtrue;
}

/* Element text or text-node content — kind-dispatched in C. */
static VALUE nf_set_binding_text(VALUE self, VALUE document,
                                 VALUE addr, VALUE content)
{
    void *node;
    int st;

    (void)self;
    resolve_binding_classes();
    if (NIL_P(rb_ivar_get(document, id_iv_c_address)))
        rb_raise(c_use_after_free_error,
                 "owning document has been freed");
    if (rb_ivar_get(document, id_iv_readonly) == Qtrue)
        rb_raise(c_readonly_error,
                 "document is readonly — mutation attempted");
    node = (void *)(uintptr_t)NUM2ULL(addr);
    rb_ivar_set(document, id_iv_version,
                LONG2FIX(FIX2LONG(rb_ivar_get(document, id_iv_version)) + 1));
    st = f_node_type(node) == NT_ELEMENT
             ? f_elem_set_text(node, StringValueCStr(content))
             : f_text_set_content(node, StringValueCStr(content));
    check_status_c(st);
    return Qtrue;
}

static VALUE nf_unlink_binding_node(VALUE self, VALUE document,
                                    VALUE addr)
{
    void *node;
    int st;

    (void)self;
    resolve_binding_classes();
    if (NIL_P(rb_ivar_get(document, id_iv_c_address)))
        rb_raise(c_use_after_free_error,
                 "owning document has been freed");
    if (rb_ivar_get(document, id_iv_readonly) == Qtrue)
        rb_raise(c_readonly_error,
                 "document is readonly — mutation attempted");
    node = (void *)(uintptr_t)NUM2ULL(addr);
    rb_ivar_set(document, id_iv_version,
                LONG2FIX(FIX2LONG(rb_ivar_get(document, id_iv_version)) + 1));
    st = f_node_unlink(node);
    check_status_c(st);
    return Qtrue;
}

/* C-bound root= (TODO.perf/33): gates + bump + engine set_root
 * in one dispatch. The caller keeps the lift decision and the
 * @root memo seed (wrap gives the right document association). */
static VALUE nf_set_binding_root(VALUE self, VALUE document,
                                 VALUE addr)
{
    void *node;
    int st;

    (void)self;
    resolve_binding_classes();
    if (NIL_P(rb_ivar_get(document, id_iv_c_address)))
        rb_raise(c_use_after_free_error,
                 "owning document has been freed");
    if (rb_ivar_get(document, id_iv_readonly) == Qtrue)
        rb_raise(c_readonly_error,
                 "document is readonly — mutation attempted");
    node = (void *)(uintptr_t)NUM2ULL(addr);
    rb_ivar_set(document, id_iv_version,
                LONG2FIX(FIX2LONG(rb_ivar_get(document, id_iv_version)) + 1));
    st = f_set_root(doc_ptr_of(document), node);
    check_status_c(st);
    return Qtrue;
}

/* ---- C-yield traversal (TODO.perf/27) ----------------------------
 * Same contracts as the Ruby FFI::Function versions without the
 * per-call closure: traverse is post-order with abort-at-self
 * (the receiver is the LAST node of its subtree in post-order,
 * so stopping at self bounds the walk exactly) and
 * stash-abort-raise exception discipline; visit passes (node,
 * entering, depth). Walk state lives on the caller's C stack —
 * nested traversals are independent. */
struct trav_state {
    VALUE document;
    /* The rb_protect state tag of a non-local block exit (0 = none;
     * else raise, throw, break or return). Re-thrown with rb_jump_tag
     * after the walk: for a throw, rb_errinfo() is the internal
     * ThrowData object — not an exception — and rb_exc_raise on it
     * faults (#732). */
    int state;
    void *self_ptr;
    int for_visit;
    /* Hoisted per-walk state (was re-resolved per node): the
     * document's wrapper cache and the iteration-scope class
     * check. #312 item 1. */
    VALUE cache;
    VALUE klass_memo_flag;
};

/* Construct-or-fetch the binding wrapper for node_ptr against the
 * per-walk hoisted cache (#312 item 1): static-ID ivar writes (no
 * per-call string interning), the scope class check precomputed. */
static VALUE trav_wrapper_for(struct trav_state *st, void *node_ptr,
                              int kind)
{
    VALUE key = ULL2NUM((uint64_t)(uintptr_t)node_ptr);
    VALUE node;
    VALUE ck = doc_klass_for_kind(st->document, kind);

    /* #340 klass-parameterized walk cache: registered consumer
     * klasses mint (and identity-cache) through the TypedData
     * path — nodes arrive already being the consumer's wrapper. */
    if (!NIL_P(ck)) {
        VALUE ncache = native_cache_of(st->document);
        node = rb_hash_aref(ncache, key);
        if (!NIL_P(node)) return node;
        return mint_consumer_node(ck, st->document, node_ptr);
    }

    node = rb_hash_aref(st->cache, key);
    if (!NIL_P(node)) return node;

    node = rb_obj_alloc(binding_klass_for(kind));
    rb_ivar_set(node, id_iv_c_address, key);
    rb_ivar_set(node, id_iv_document, st->document);
    rb_ivar_set(node, id_iv_parent, Qnil);
    VALUE fast = st->klass_memo_flag;
    rb_ivar_set(node, id_iv_structure_memoizable, fast);
    rb_ivar_set(node, id_iv_native_fast, fast);
    rb_ivar_set(node, id_iv_pub_document,
                fast == Qtrue ? st->document : Qnil);
    rb_ivar_set(node, id_iv_addr_reads_fast, Qtrue);
    rb_ivar_set(node, id_iv_node_type, INT2FIX(kind));
    rb_hash_aset(st->cache, key, node);
    return node;
}

static VALUE trav_yield_one(VALUE arg)
{
    return rb_yield(arg);
}

static int trav_cb(void *node_ptr, void *user)
{
    struct trav_state *st = user;
    VALUE node;
    int kind, state;

    if (st->state)
        return 1;
    kind = f_node_type(node_ptr);
    node = trav_wrapper_for(st, node_ptr, kind);
    rb_protect(trav_yield_one, node, &state);
    if (state) {
        st->state = state;
        return 1; /* abort the walk */
    }
    return node_ptr == st->self_ptr ? 1 : 0; /* abort-at-self */
}

static VALUE nf_traverse_binding(VALUE self, VALUE document,
                                 VALUE addr)
{
    struct trav_state st;

    (void)self;
    resolve_binding_classes();
    st.document = document;
    st.state = 0;
    st.self_ptr = (void *)(uintptr_t)NUM2ULL(addr);
    st.cache = binding_cache_of(document);
    st.klass_memo_flag =
        rb_obj_class(document) == c_iteration_scope ? Qfalse : Qtrue;
    st.for_visit = 0;
    f_node_traverse(st.self_ptr, 1 /* TRAVERSE_POST_ORDER */,
                    trav_cb, &st);
    if (st.state)
        rb_jump_tag(st.state);
    return Qnil;
}

struct visit_yield_args {
    VALUE node, entering, depth;
};

static VALUE trav_yield_args(VALUE arg)
{
    struct visit_yield_args *a = (struct visit_yield_args *)arg;
    return rb_yield_values(3, a->node, a->entering, a->depth);
}

/* Engine visit callback order is (user, node, entering, depth) —
 * the Ruby closure's |_, node_ptr, entering, depth| mirrors it. */
static void visit_cb(void *user, void *node_ptr, int entering,
                     int depth)
{
    /* visit's engine signature cannot abort; exceptions are
     * stashed and every later node is skipped — the raise
     * happens after the walk, same observable outcome. */
    struct trav_state *st = user;
    struct visit_yield_args va;
    VALUE node;
    int kind, state;

    if (st->state)
        return;
    kind = f_node_type(node_ptr);
    node = trav_wrapper_for(st, node_ptr, kind);
    va.node = node;
    va.entering = entering ? Qtrue : Qfalse;
    va.depth = INT2NUM(depth);
    rb_protect(trav_yield_args, (VALUE)&va, &state);
    if (state)
        st->state = state;
}

static VALUE nf_visit_binding(VALUE self, VALUE document, VALUE addr)
{
    struct trav_state st;

    (void)self;
    resolve_binding_classes();
    st.document = document;
    st.state = 0;
    st.self_ptr = (void *)(uintptr_t)NUM2ULL(addr);
    st.cache = binding_cache_of(document);
    st.klass_memo_flag =
        rb_obj_class(document) == c_iteration_scope ? Qfalse : Qtrue;
    st.for_visit = 1;
    /* ALWAYS the two-event engine call: this seam backs the PUBLIC
     * Node#visit, whose contract (specs since libleptris 1.9.20)
     * is (node, entering, depth) enter/leave PAIRS. Entering-only
     * walks belong to visit_entering_binding below — swapping the
     * call here silently dropped every leaving callback and broke
     * the contract. */
    f_node_visit(st.self_ptr, visit_cb, &st);
    if (st.state)
        rb_jump_tag(st.state);
    return Qnil;
}

/* Entering-only walk (libleptris #1332): one callback per node.
 * Yields the same (node, true, depth) shape as visit_binding — the
 * entering argument is constant true here, but keeping the 3-arity
 * yield lets a block be shared between the two walk modes. */
static VALUE nf_visit_entering_binding(VALUE self, VALUE document,
                                       VALUE addr)
{
    struct trav_state st;

    (void)self;
    if (!f_node_visit_entering)
        return nf_visit_binding(self, document, addr);
    resolve_binding_classes();
    st.document = document;
    st.state = 0;
    st.self_ptr = (void *)(uintptr_t)NUM2ULL(addr);
    st.cache = binding_cache_of(document);
    st.klass_memo_flag =
        rb_obj_class(document) == c_iteration_scope ? Qfalse : Qtrue;
    st.for_visit = 1;
    f_node_visit_entering(st.self_ptr, visit_cb, &st);
    if (st.state)
        rb_jump_tag(st.state);
    return Qnil;
}

/* ---- Address-based fills (TODO.perf/28) -------------------------
 * Pure reads of node-local data — no cache, no version — the
 * same shapes the inner_html pass uses. */
static VALUE nf_fast_text_content(VALUE self, VALUE addr)
{
    const char *s;
    (void)self;
    s = f_text_content((void *)(uintptr_t)NUM2ULL(addr));
    return s ? rb_utf8_str_new_cstr(s) : Qnil;
}

static VALUE nf_fast_comment_content(VALUE self, VALUE addr)
{
    const char *s;
    (void)self;
    s = f_comment_content((void *)(uintptr_t)NUM2ULL(addr));
    return s ? rb_utf8_str_new_cstr(s) : Qnil;
}

static VALUE nf_fast_cdata_content(VALUE self, VALUE addr)
{
    const char *s;
    (void)self;
    s = f_cdata_content((void *)(uintptr_t)NUM2ULL(addr));
    return s ? rb_utf8_str_new_cstr(s) : Qnil;
}

static VALUE nf_fast_pi_target(VALUE self, VALUE addr)
{
    const char *s;
    (void)self;
    s = f_pi_target((void *)(uintptr_t)NUM2ULL(addr));
    return s ? rb_utf8_str_new_cstr(s) : Qnil;
}

static VALUE nf_fast_pi_data(VALUE self, VALUE addr)
{
    const char *s;
    (void)self;
    s = f_pi_data((void *)(uintptr_t)NUM2ULL(addr));
    return s ? rb_utf8_str_new_cstr(s) : Qnil;
}

/* Shared construction for address-walk faces (TODO.perf/30):
 * cache lookup + kind-dispatched binding wrapper. */
static VALUE wrap_addr_node(VALUE document, void *ptr)
{
    VALUE cache, key, node;
    int kind;

    kind = f_node_type(ptr);
    cache = binding_cache_of(document);
    key = ULL2NUM((uint64_t)(uintptr_t)ptr);
    node = rb_hash_aref(cache, key);
    if (NIL_P(node)) {
        node = rb_obj_alloc(binding_klass_for(kind));
        rb_iv_set(node, "@c_address", key);
        rb_iv_set(node, "@document", document);
        rb_iv_set(node, "@parent", Qnil);
        if (rb_obj_class(document) == c_iteration_scope) {
            rb_iv_set(node, "@structure_memoizable", Qfalse);
            rb_iv_set(node, "@native_fast", Qfalse);
            rb_iv_set(node, "@pub_document", Qnil);
        } else {
            rb_iv_set(node, "@structure_memoizable", Qtrue);
            rb_iv_set(node, "@native_fast", Qtrue);
            rb_iv_set(node, "@pub_document", document);
        }
        rb_iv_set(node, "@addr_reads_fast", Qtrue);
        rb_iv_set(node, "@node_type", INT2FIX(kind));
        rb_hash_aset(cache, key, node);
    }
    return node;
}

/* First element child in one C walk (text-heavy parents paid two
 * FFI calls per skipped sibling). */
static VALUE nf_first_element_child(VALUE self, VALUE document,
                                    VALUE addr)
{
    void *p;

    (void)self;
    resolve_binding_classes();
    for (p = f_first_child((void *)(uintptr_t)NUM2ULL(addr));
         p != NULL; p = f_next_sibling(p)) {
        if (f_node_type(p) == NT_ELEMENT)
            return wrap_addr_node(document, p);
    }
    return Qnil;
}

/* Last element child in one C walk (the batch fetch materialized
 * every child to keep one). */
static VALUE nf_last_element_child(VALUE self, VALUE document,
                                   VALUE addr)
{
    void *p, *last = NULL;

    (void)self;
    resolve_binding_classes();
    for (p = f_first_child((void *)(uintptr_t)NUM2ULL(addr));
         p != NULL; p = f_next_sibling(p)) {
        if (f_node_type(p) == NT_ELEMENT)
            last = p;
    }
    return last ? wrap_addr_node(document, last) : Qnil;
}

/* Owned string: copy + free through the engine's seam (the
 * read_owned_string protocol). */
static VALUE nf_fast_path(VALUE self, VALUE addr)
{
    const char *s;
    VALUE out;
    (void)self;
    s = f_node_xpath((void *)(uintptr_t)NUM2ULL(addr));
    if (!s)
        return Qnil;
    out = rb_utf8_str_new_cstr(s);
    f_free_str((void *)s);
    return out;
}

/* C-bound insert family (TODO.perf/14): prepend / insert-after /
 * insert-before share append's gates + predicate + bump shape.
 * mode: 1 prepend, 2 after, 3 before (anchor = receiver). */
static VALUE nf_insert_binding_child(VALUE self, VALUE document,
                                     VALUE anchor_addr, VALUE child_addr,
                                     VALUE mode)
{
    void *anchor, *child;
    const char *uri;
    int st, m;

    (void)self;
    resolve_binding_classes();
    if (NIL_P(rb_ivar_get(document, id_iv_c_address)))
        rb_raise(c_use_after_free_error,
                 "owning document has been freed");
    if (rb_ivar_get(document, id_iv_readonly) == Qtrue)
        rb_raise(c_readonly_error,
                 "document is readonly — mutation attempted");
    anchor = (void *)(uintptr_t)NUM2ULL(anchor_addr);
    child = (void *)(uintptr_t)NUM2ULL(child_addr);
    m = FIX2INT(mode);
    if (f_node_type(child) == NT_ELEMENT) {
        if (f_elem_ns_count(child) > 0)
            return Qnil;
        uri = f_elem_ns(child);
        if (uri && *uri)
            return Qnil;
    }
    rb_ivar_set(document, id_iv_version,
                LONG2FIX(FIX2LONG(rb_ivar_get(document, id_iv_version)) + 1));
    switch (m) {
    case 1:  st = f_prepend_child(anchor, child); break;
    case 2:  st = f_insert_after(anchor, child);  break;
    case 3:  st = f_insert_before(anchor, child); break;
    default:
        rb_raise(c_arg_error, "invalid insert mode %d", m);
        return Qnil;
    }
    check_status_c(st);
    return Qtrue;
}

/* Builder factories (#149): create in C, wrap as NativeNode — no
 * FFI::Pointer, no Ruby wrap_fresh path. */
static VALUE nn_create_element(int argc, VALUE *argv, VALUE klass)
{
    VALUE document, name, mx_context, mx_adapter;
    void *ptr;
    VALUE mk, node;
    (void)klass;
    /* Optional (context, adapter): when the consumer passes its
     * contract state, the mint pre-writes the ivars in C and the
     * consumer's Ruby prime pass disappears from the build path. */
    rb_scan_args(argc, argv, "22", &document, &name,
                 &mx_context, &mx_adapter);
    mk = doc_klass_for_kind(document, 0);
    ptr = f_elem_create(doc_ptr_of(document), StringValueCStr(name));
    if (!ptr)
        rb_raise(c_runtime_error, "leptris_element_create failed");
    /* #340: registered documents mint their element klass here too —
     * the unattached create factories are the build path (moxml's
     * create_element per record); plain NativeNode here forced the
     * consumer into wrapper-mode bridging for the whole document. */
    if (!NIL_P(mk)) {
        node = mint_consumer_node(mk, document, ptr);
        if (!NIL_P(mx_context)) {
            /* The identity contract (#508): @native is the node
             * itself — exactly what the consumer's prime pass wrote.
             * Writing it here lets that pass disappear. */
            rb_ivar_set(node, id_iv_mx_native, node);
            rb_ivar_set(node, id_iv_mx_context, mx_context);
            rb_ivar_set(node, id_iv_mx_adapter, mx_adapter);
            mx_prime_node(node, mx_context, mx_adapter);
        }
        return node;
    }
    return wrap_new(document, ptr);
}

static VALUE nn_create_text(VALUE klass, VALUE document, VALUE content)
{
    void *ptr;
    VALUE mk = doc_klass_for_kind(document, 1);
    (void)klass;
    ptr = f_text_create(doc_ptr_of(document), StringValueCStr(content));
    if (!ptr)
        rb_raise(c_runtime_error, "leptris_text_node_create failed");
    if (!NIL_P(mk))
        return mint_consumer_node(mk, document, ptr);
    return wrap_new(document, ptr);
}

static VALUE nn_create_child(VALUE self, VALUE name)
{
    struct native_node *n;
    void *ptr;
    VALUE out;
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    document_advance_version(n->document);
    ptr = f_create_child(n->ptr, StringValueCStr(name));
    if (!ptr)
        rb_raise(c_runtime_error, "leptris_element_create_child failed");
    out = wrap_new(n->document, ptr);
    return out;
}

/* The #204 write row: gates + version bump + engine set in ONE C
 * frame on the TypedData self — the caller skips the binding
 * wrapper's Ruby arg plumbing (nf_set_binding_attribute's
 * discipline, parameterized by subclass). */
static VALUE nn_set_attribute(VALUE self, VALUE name, VALUE value)
{
    struct native_node *n;
    int st;

    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    document_advance_version(n->document);
    st = f_set_attr(n->ptr, RSTRING_PTR(StringValue(name)),
                    StringValueCStr(value));
    if (st != 0)
        rb_raise(c_runtime_error,
                 "leptris_element_set_attribute failed (%d)", st);
    return value;
}

static VALUE nn_append_child(VALUE self, VALUE child)
{
    struct native_node *n, *c;
    int rc;
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    TypedData_Get_Struct(child, struct native_node, &nn_type, c);
    document_advance_version(n->document);
    rc = f_append_child(n->ptr, c->ptr);
    if (rc != 0)
        rb_raise(c_runtime_error, "leptris_element_append_child failed (%d)", rc);
    return child;
}

static VALUE nn_set_root(VALUE klass, VALUE document, VALUE element)
{
    struct native_node *n;
    int rc;
    (void)klass;
    TypedData_Get_Struct(element, struct native_node, &nn_type, n);
    document_advance_version(document);
    rc = f_set_root(doc_ptr_of(document), n->ptr);
    if (rc != 0)
        rb_raise(c_runtime_error, "leptris_document_set_root failed (%d)", rc);
    return element;
}

/* TODO.perf/39(a) (leptris-ruby#622 ask 1): hot readers
 * parameterized by subclass. Consumers whose wrapper classes SUBCLASS
 * NativeNode (klass injection, #340) shadow these C methods with
 * included Ruby modules — every shadowed read pays an
 * UnboundMethod#bind_call frame (~the whole difference between the
 * facade's ~331ns reads and the binding's ~160ns seam). This entry
 * defines the SAME C functions (same bodies, same walk-memos, same
 * TypedData type) DIRECTLY on the consumer's subclass, so lookup
 * answers in C with no module shadow in the chain.
 *
 * The consumer decides which classes get the hot surface: a
 * per-document klass map (#340) can route entity-bearing documents
 * to contract classes and clean documents to hot classes, keeping
 * any Ruby-side value post-processing exactly where it is still
 * needed.
 *
 * Re-defining a method that already exists on the class replaces it
 * (Ruby semantics); calling twice is harmless. The class must be the
 * consumer's NativeNode subclass or NativeNode itself — a non-
 * TypedData class would crash on first read, so the type is checked
 * here against the registry. */
/* ---- moxml-native consumer-contract binding (lutaml/moxml#548,
 * leptris-ruby#634) ----------------------------------------------
 * The factory-parameterized contract: the consumer registers its
 * shape factories ONCE per klass, and the binding defines the
 * contract's hot methods IN C — children serving the #530 memo'd
 * list wrapped by the consumer's set factory (the contract-required
 * object constructed without the Ruby dispatch chain), attribute
 * serving the engine's decode-authoritative getter wrapped by the
 * attribute factory. The context rides the primed @mx_context ivar
 * (the wrap path writes it); unprimed instances pass nil. */
static VALUE cc_children(VALUE self)
{
    VALUE list = nn_children(self);
    VALUE factory =
        rb_attr_get(rb_obj_class(self), id_cs_factory);
    VALUE context = mx_node_context(self);
    if (NIL_P(factory)) return list;
    return rb_funcall(factory, rb_intern("new"), 2, list, context);
}

static VALUE cc_attribute(VALUE self, VALUE name)
{
    struct native_node *n;
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    VALUE factory = rb_attr_get(rb_obj_class(self), id_af_factory);
    if (NIL_P(factory)) return Qnil;
    const char *needle = StringValueCStr(name);
    /* Walk to the ATTRIBUTE pointer: the value comes from the
     * decode-authoritative getter and the namespace URI from the
     * attr-level face - both need the attr pointer, not the node. */
    for (void *a = f_attr_first(n->ptr); a; a = f_attr_next(a)) {
        const char *an = f_attr_name(a);
        if (!an || strcmp(an, needle) != 0) continue;
        const char *v = f_attr_value(n->ptr, a);
        if (!v) return Qnil;
        const char *uri = e_attr_ns_uri ? e_attr_ns_uri(a) : NULL;
        return rb_funcall(factory, rb_intern("new"), 4,
                          rb_utf8_str_new_cstr(an),
                          rb_utf8_str_new_cstr(v), self,
                          uri ? rb_utf8_str_new_cstr(uri) : Qnil);
    }
    return Qnil;
}

static VALUE nf_bind_consumer_contract(VALUE self, VALUE klass,
                                       VALUE set_factory,
                                       VALUE attr_factory)
{
    (void)self;
    if (!RB_TYPE_P(klass, T_CLASS))
        rb_raise(rb_eTypeError, "expected a class");
    if (klass != c_native_node &&
        rb_class_inherited_p(klass, c_native_node) != Qtrue)
        rb_raise(rb_eTypeError,
                 "the class must subclass Leptris::XML::NativeNode");
    rb_ivar_set(klass, id_cs_factory, set_factory);
    rb_ivar_set(klass, id_af_factory, attr_factory);
    rb_define_method(klass, "children", cc_children, 0);
    rb_define_method(klass, "attribute", cc_attribute, 1);
    return Qtrue;
}

static VALUE nf_define_hot_readers(VALUE self, VALUE klass)
{
    (void)self;
    if (!RB_TYPE_P(klass, T_CLASS))
        rb_raise(rb_eTypeError, "expected a class");
    if (klass != c_native_node &&
        rb_class_inherited_p(klass, c_native_node) != Qtrue)
        rb_raise(rb_eTypeError,
                 "the class must subclass Leptris::XML::NativeNode");
    rb_define_method(klass, "name", nn_name, 0);
    rb_define_method(klass, "content", nn_content, 0);
    rb_define_method(klass, "attribute", nn_attribute, 1);
    return Qtrue;
}

/* ---- Embedded consumer-contract slots (leptris-ruby#808) ---------
 * moxml's walk contract writes five-plus state fields per wrapper on
 * a cold walk (context, adapter, native identity, parent link,
 * document stamp, children memo + generation). On a TypedData wrapper
 * every first ivar write allocates a hidden fields table (two per
 * wrapper, 5,400 allocations on the 2,700-wrapper catalog walk), so
 * the contract state lives in C struct slots instead. The moxml
 * Identity classes (and their hot subclasses) reach the slots through
 * the contract_* methods below; slots are zero-filled (= unset) by
 * the TypedData allocation and hold Ruby values marked in nn_mark. */
static int slot_set_p(VALUE v) { return v != Qnil && v != Qfalse; }

static VALUE slot_get(VALUE v) { return slot_set_p(v) ? v : Qnil; }

/* Dual-written consumer contract (leptris-ruby#808): the build / xpath
 * bulk faces prime the contract state in C. Write the embedded struct
 * slots so slot-backed consumer classes (moxml's Embedded Identity
 * wrappers) see it, while the legacy @native/@context/@adapter ivars
 * stay for consumers whose own classes read them. */
static void mx_prime_node(VALUE node, VALUE mx_context, VALUE mx_adapter)
{
    struct native_node *n;
    if (!rb_typeddata_is_kind_of(node, &nn_type))
        return;
    TypedData_Get_Struct(node, struct native_node, &nn_type, n);
    n->mx_native = node;
    n->mx_context = mx_context;
    n->mx_adapter = mx_adapter;
}

static int mx_primed_p(VALUE node)
{
    struct native_node *n;
    if (rb_typeddata_is_kind_of(node, &nn_type)) {
        TypedData_Get_Struct(node, struct native_node, &nn_type, n);
        if (slot_set_p(n->mx_context))
            return 1;
    }
    return rb_ivar_defined(node, id_iv_mx_context) ? 1 : 0;
}

static VALUE mx_node_context(VALUE node)
{
    struct native_node *n;
    if (rb_typeddata_is_kind_of(node, &nn_type)) {
        TypedData_Get_Struct(node, struct native_node, &nn_type, n);
        if (slot_set_p(n->mx_context))
            return n->mx_context;
    }
    return rb_ivar_get(node, id_iv_mx_context);
}

static VALUE mx_node_adapter(VALUE node)
{
    struct native_node *n;
    if (rb_typeddata_is_kind_of(node, &nn_type)) {
        TypedData_Get_Struct(node, struct native_node, &nn_type, n);
        if (slot_set_p(n->mx_adapter))
            return n->mx_adapter;
    }
    return rb_ivar_get(node, id_iv_mx_adapter);
}

static unsigned long serialize_epoch(void);

static VALUE nn_contract_prime(VALUE self, VALUE context, VALUE adapter)
{
    struct native_node *n;
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    n->mx_native = self;
    n->mx_context = context;
    n->mx_adapter = adapter;
    return self;
}

static VALUE nn_contract_primed_p(VALUE self)
{
    struct native_node *n;
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    return slot_set_p(n->mx_native) ? Qtrue : Qfalse;
}

static VALUE nn_contract_context(VALUE self)
{
    struct native_node *n;
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    return slot_get(n->mx_context);
}

static VALUE nn_contract_adapter(VALUE self)
{
    struct native_node *n;
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    return slot_get(n->mx_adapter);
}

static VALUE nn_contract_native(VALUE self)
{
    struct native_node *n;
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    return slot_get(n->mx_native);
}

static VALUE nn_contract_native_set(VALUE self, VALUE value)
{
    struct native_node *n;
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    n->mx_native = value;
    return value;
}

static VALUE nn_contract_node_type(VALUE self)
{
    struct native_node *n;
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    return slot_get(n->mx_node_type);
}

static VALUE nn_contract_node_type_set(VALUE self, VALUE value)
{
    struct native_node *n;
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    n->mx_node_type = value;
    return value;
}

static VALUE nn_contract_parent(VALUE self)
{
    struct native_node *n;
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    return slot_get(n->mx_parent);
}

static VALUE nn_contract_parent_set(VALUE self, VALUE value)
{
    struct native_node *n;
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    n->mx_parent = value;
    return value;
}

static VALUE nn_contract_stamp(VALUE self)
{
    struct native_node *n;
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    return slot_get(n->mx_stamp);
}

static VALUE nn_contract_stamp_set(VALUE self, VALUE value)
{
    struct native_node *n;
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    n->mx_stamp = value;
    return value;
}

static VALUE nn_contract_children(VALUE self)
{
    struct native_node *n;
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    return slot_get(n->mx_children);
}

static VALUE nn_contract_children_set(VALUE self, VALUE value)
{
    struct native_node *n;
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    n->mx_children = value;
    return value;
}

static VALUE nn_contract_children_gen(VALUE self)
{
    struct native_node *n;
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    return slot_get(n->mx_children_gen);
}

static VALUE nn_contract_children_gen_set(VALUE self, VALUE value)
{
    struct native_node *n;
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    n->mx_children_gen = value;
    return value;
}

/* Hot element `text` (#808): the element text read with the
 * non-entity fast path in C. nn_content computes and memo-stores the
 * element text; a UTF-8 value with neither entity-marker spelling
 * returns directly (the Read contract's common branch). Anything
 * else (non-UTF-8 or a marker byte) delegates back to the Ruby
 * contract method `__text_ruby`, which owns the restore semantics. */
static int has_entity_marker_bytes(const char *p, long len)
{
    const char *cur = p;
    const char *end = p + len;
    while ((cur = memchr(cur, 0xEF, (size_t)(end - cur)))) {
        if (end - cur >= 6 && memcmp(cur, "\xEF\xBF\xBC\xEF\xBB\xBF", 6) == 0)
            return 1;
        cur++;
    }
    cur = p;
    while ((cur = memchr(cur, '&', (size_t)(end - cur)))) {
        if (end - cur >= 8 && memcmp(cur, "&#xFFFC;", 8) == 0)
            return 1;
        cur++;
    }
    return 0;
}

static VALUE nn_hot_text(VALUE self)
{
    VALUE value = nn_content(self);
    if (!RB_TYPE_P(value, T_STRING))
        return value;
    if (rb_enc_get(value) != rb_utf8_encoding())
        return rb_funcall(self, id_text_ruby, 0);
    if (has_entity_marker_bytes(RSTRING_PTR(value), RSTRING_LEN(value)))
        return rb_funcall(self, id_text_ruby, 0);
    return value;
}

static VALUE nf_define_hot_text(VALUE self, VALUE klass)
{
    (void)self;
    if (!RB_TYPE_P(klass, T_CLASS))
        rb_raise(rb_eTypeError, "expected a class");
    if (klass != c_native_node &&
        rb_class_inherited_p(klass, c_native_node) != Qtrue)
        rb_raise(rb_eTypeError,
                 "the class must subclass Leptris::XML::NativeNode");
    rb_define_method(klass, "text", nn_hot_text, 0);
    return Qtrue;
}

/* Shared hot-walk helpers (#808/#2608) used by both the full
 * `children` face and the element-only `elements` face. */

/* Resolve and validate the document-state stamp: the inherited mx_stamp
 * is trusted while the children generation and serialize epoch still
 * match; otherwise the consumer's Ruby `doc_state_stamp` recomputes.
 * Returns 1 (writing the stamp and its epoch) only for a Fixnum stamp
 * whose low bits say the document is clean (entity-free, ...); 0 means
 * the caller delegates to its Ruby contract method. */
static int nn_hot_stamp(VALUE self, struct native_node *n, VALUE gen,
                        VALUE *stamp_out, unsigned long *epoch_out)
{
    unsigned long epoch = serialize_epoch();
    VALUE stamp = n->mx_stamp;

    if (!slot_set_p(stamp) || n->mx_stamp_gen != gen ||
        n->mx_stamp_epoch != epoch) {
        stamp = rb_funcall(self, id_doc_state_stamp, 0);
        if (!FIXNUM_P(stamp))
            return 0;
        n->mx_stamp = stamp;
        n->mx_stamp_gen = gen;
        n->mx_stamp_epoch = epoch;
    }
    if ((FIX2LONG(stamp) & 3) != 0)
        return 0;
    *stamp_out = stamp;
    *epoch_out = epoch;
    return 1;
}

/* Bulk contract-slot placement + prewrapped NodeSet build shared by
 * the hot children and hot element-children faces: one pass validates
 * every row is a contract wrapper (NativeNode TypedData carrying the
 * consumer Node module), primes an unprimed row in place, attaches
 * the traversal parent and hands the parent's resolved stamp down
 * only when the parent link differs (a revisit under the same parent
 * is a no-op), then builds the NodeSet directly (prewrapped + adopted
 * at this generation, so NodeSet#each serves the rows with no per-row
 * Ruby adoption). Returns Qnil when a row fails the contract — a
 * prior row already primed with these same values is harmless if a
 * later row forces the caller's Ruby fallback. */
static VALUE nn_prewrap_rows(VALUE self, VALUE rows, VALUE ctx, VALUE adapter,
                             VALUE gen, VALUE stamp, unsigned long epoch)
{
    long i, len = RARRAY_LEN(rows);
    VALUE ns;

    for (i = 0; i < len; i++) {
        VALUE row = rb_ary_entry(rows, i);
        struct native_node *cn;
        if (!rb_typeddata_is_kind_of(row, &nn_type) ||
            !rb_obj_is_kind_of(row, m_moxml_node))
            return Qnil;
        TypedData_Get_Struct(row, struct native_node, &nn_type, cn);
        if (!slot_set_p(cn->mx_context)) {
            cn->mx_native = row;
            cn->mx_context = ctx;
            cn->mx_adapter = adapter;
        }
        if (cn->mx_parent != self) {
            cn->mx_parent = self;
            cn->mx_stamp = stamp;
            cn->mx_stamp_gen = gen;
            cn->mx_stamp_epoch = epoch;
        }
    }
    ns = rb_obj_alloc(c_moxml_node_set);
    if (NIL_P(ns))
        return Qnil;
    rb_ivar_set(ns, id_nodes, rows);
    rb_ivar_set(ns, id_iv_mx_context, ctx);
    rb_ivar_set(ns, id_iv_parent_node, self);
    rb_ivar_set(ns, id_iv_prewrapped, Qtrue);
    rb_ivar_set(ns, id_iv_adopted_gen, gen);
    return ns;
}

/* Hot `children` (#808): the full prewrapped walk contract in C —
 * memo check (generation-stamped), document-state stamp validation
 * (inherited at adoption, Ruby recompute only when the children
 * generation moved), C subtree prime, bulk placement of the contract
 * slots on every child wrapper, and a NodeSet built directly
 * (prewrapped + adopted at this generation, so NodeSet#each serves
 * the rows with no per-row Ruby adoption). The entity-bearing /
 * unprimed / non-Identity paths delegate to the Ruby contract
 * (`__children_ruby`), keeping one owner for the slow semantics. */
static VALUE nn_hot_children(VALUE self)
{
    struct native_node *n;
    VALUE ctx, gen, stamp, rows, adapter, ns;
    unsigned long epoch;

    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    ctx = n->mx_context;
    if (!slot_set_p(ctx) || !slot_set_p(c_moxml_node_set))
        return rb_funcall(self, id_children_ruby, 0);
    gen = rb_ivar_get(ctx, id_children_generation);
    if (NIL_P(gen))
        gen = INT2FIX(0);
    if (n->mx_children_gen == gen && slot_set_p(n->mx_children))
        return n->mx_children;
    n->mx_children_gen = gen;
    n->mx_children = Qnil;
    if (!nn_hot_stamp(self, n, gen, &stamp, &epoch))
        return rb_funcall(self, id_children_ruby, 0);
    adapter = n->mx_adapter;
    if (!slot_set_p(adapter))
        return rb_funcall(self, id_children_ruby, 0);
    rows = nn_children(self);
    if (!RB_TYPE_P(rows, T_ARRAY))
        return rb_funcall(self, id_children_ruby, 0);
    ns = nn_prewrap_rows(self, rows, ctx, adapter, gen, stamp, epoch);
    if (NIL_P(ns))
        return rb_funcall(self, id_children_ruby, 0);
    n->mx_children = ns;
    return ns;
}

/* Hot `elements` (#2608): the element-children walk contract in C —
 * the element-only counterpart of nn_hot_children. Generation-stamped
 * memo (mx_elems/mx_elems_gen), the shared document-state stamp
 * validation (the mx_stamp slots inherited from the parent's children
 * adoption, Ruby doc_state_stamp recompute only when the children
 * generation or serialize epoch moved), the version-memoized element
 * list from nn_element_children, bulk contract-slot placement, and a
 * prewrapped NodeSet built directly (prewrapped + adopted at this
 * generation, so NodeSet#each serves the rows with no per-row Ruby
 * adoption). The entity-bearing / unprimed / non-Identity paths
 * delegate to the Ruby contract (`__elements_ruby`), the element
 * counterpart of `__children_ruby`. */
static VALUE nn_hot_element_children(VALUE self)
{
    struct native_node *n;
    VALUE ctx, gen, stamp, rows, adapter, ns;
    unsigned long epoch;

    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    ctx = n->mx_context;
    if (!slot_set_p(ctx) || !slot_set_p(c_moxml_node_set))
        return rb_funcall(self, id_elements_ruby, 0);
    gen = rb_ivar_get(ctx, id_children_generation);
    if (NIL_P(gen))
        gen = INT2FIX(0);
    if (n->mx_elems_gen == gen && slot_set_p(n->mx_elems))
        return n->mx_elems;
    n->mx_elems_gen = gen;
    n->mx_elems = Qnil;
    if (!nn_hot_stamp(self, n, gen, &stamp, &epoch))
        return rb_funcall(self, id_elements_ruby, 0);
    adapter = n->mx_adapter;
    if (!slot_set_p(adapter))
        return rb_funcall(self, id_elements_ruby, 0);
    rows = nn_element_children(self);
    if (!RB_TYPE_P(rows, T_ARRAY))
        return rb_funcall(self, id_elements_ruby, 0);
    ns = nn_prewrap_rows(self, rows, ctx, adapter, gen, stamp, epoch);
    if (NIL_P(ns))
        return rb_funcall(self, id_elements_ruby, 0);
    n->mx_elems = ns;
    return ns;
}

/* Validate the hot-walk contract classes and register them (shared by
 * define_hot_children and define_hot_element_children). */
static void nf_hot_contract_classes(VALUE klass, VALUE node_set_klass,
                                    VALUE node_module)
{
    if (!RB_TYPE_P(klass, T_CLASS))
        rb_raise(rb_eTypeError, "expected a class");
    if (klass != c_native_node &&
        rb_class_inherited_p(klass, c_native_node) != Qtrue)
        rb_raise(rb_eTypeError,
                 "the class must subclass Leptris::XML::NativeNode");
    if (!RB_TYPE_P(node_set_klass, T_CLASS))
        rb_raise(rb_eTypeError, "expected the NodeSet class");
    if (!RB_TYPE_P(node_module, T_MODULE))
        rb_raise(rb_eTypeError, "expected the Moxml::Node module");
    if (!slot_set_p(c_moxml_node_set)) {
        c_moxml_node_set = node_set_klass;
        rb_gc_register_mark_object(c_moxml_node_set);
    }
    if (!slot_set_p(m_moxml_node)) {
        m_moxml_node = node_module;
        rb_gc_register_mark_object(m_moxml_node);
    }
}

static VALUE nf_define_hot_children(VALUE self, VALUE klass,
                                    VALUE node_set_klass,
                                    VALUE node_module)
{
    (void)self;
    nf_hot_contract_classes(klass, node_set_klass, node_module);
    rb_define_method(klass, "children", nn_hot_children, 0);
    return Qtrue;
}

/* C hot element-children contract (#2608): installs the prewrapped
 * NodeSet faces `elements` and `element_children` on the consumer's
 * NativeNode subclass. The class must define `__elements_ruby`, the
 * Ruby slow path for entity-bearing documents and unprimed wrappers
 * (the element counterpart of `__children_ruby`). */
static VALUE nf_define_hot_element_children(VALUE self, VALUE klass,
                                            VALUE node_set_klass,
                                            VALUE node_module)
{
    (void)self;
    nf_hot_contract_classes(klass, node_set_klass, node_module);
    rb_define_method(klass, "elements", nn_hot_element_children, 0);
    rb_define_method(klass, "element_children", nn_hot_element_children, 0);
    return Qtrue;
}

/* Fast NodeSet#each (#808): the prewrapped, adopted-at-current-
 * generation path served directly in C (no context children_generation
 * method dispatch, no &block proc round trip through Array#each).
 * Every other shape (no block, non-Array/lazy rows, stale generation,
 * non-prewrapped sets) forwards to the Ruby method `__each_ruby` with
 * the caller's block intact. */
static VALUE nn_node_set_each(VALUE self)
{
    VALUE nodes, ctx, adopted, gen;
    long i;

    if (!rb_block_given_p())
        return rb_funcall(self, id_each_ruby, 0);
    nodes = rb_ivar_get(self, id_nodes);
    if (RTEST(rb_ivar_get(self, id_iv_prewrapped)) &&
        RB_TYPE_P(nodes, T_ARRAY)) {
        ctx = rb_ivar_get(self, id_iv_mx_context);
        if (!NIL_P(ctx)) {
            gen = rb_ivar_get(ctx, id_children_generation);
            if (NIL_P(gen))
                gen = INT2FIX(0);
            adopted = rb_ivar_get(self, id_iv_adopted_gen);
            if (adopted == gen) {
                for (i = 0; i < RARRAY_LEN(nodes); i++)
                    rb_yield(rb_ary_entry(nodes, i));
                return self;
            }
        }
    }
    return rb_funcall_passing_block(self, id_each_ruby, 0, NULL);
}

static VALUE nf_define_node_set_each(VALUE self, VALUE klass)
{
    (void)self;
    if (!RB_TYPE_P(klass, T_CLASS))
        rb_raise(rb_eTypeError, "expected the NodeSet class");
    rb_define_method(klass, "each", nn_node_set_each, 0);
    return Qtrue;
}

/* NativeNode surface completion (TODO.perf/05): bulk attribute
 * hash (name => value, one C walk, no per-attr Ruby frames) and
 * the position readers. */
static VALUE nn_attributes(VALUE self)
{
    struct native_node *n;
    VALUE hash;
    void *attr;

    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    hash = rb_hash_new();
    /* leptris#1712: duck-typed consumers pass non-element handles
     * (svg_conform's remediation walks text nodes with an
     * element? probe that answers on #name). The element attr
     * overlay sits 4 bytes past a 32-byte text struct — the next
     * node's type word — so an unchecked decode hands C a dangling
     * attr == node + 1 and the first string read segfaults. */
    if (f_node_type(n->ptr) != WS_NODE_ELEMENT)
        return hash;
    attr = f_attr_first(n->ptr);
    while (attr) {
        const char *name = f_attr_name(attr);
        const char *value = f_attr_value(n->ptr, attr);
        rb_hash_aset(hash,
                     name ? rb_utf8_str_new_cstr(name) : Qnil,
                     value ? rb_utf8_str_new_cstr(value) : Qnil);
        attr = f_attr_next(attr);
    }
    return hash;
}

static VALUE nn_line(VALUE self)
{
    struct native_node *n;
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    return UINT2NUM(f_node_line(n->ptr));
}

static VALUE nn_byte_offset(VALUE self)
{
    struct native_node *n;
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    return ULL2NUM((uint64_t)f_node_offset(n->ptr));
}

/* The owning binding Document (moxml #213: adapters route
 * native.document exactly like Node#document). */
/* leptris-ruby#460: the last contract face that was Ruby-only.
 * Element set-text / text set-content with the same freed and
 * readonly gates as set_binding_text, defined on the C class so
 * subclasses inherit it at native speed. The version bump (via
 * document_advance_version) invalidates the content memo. */
static VALUE nn_content_set(VALUE self, VALUE content)
{
    struct native_node *n;
    int st;
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    if (NIL_P(rb_ivar_get(n->document, id_iv_c_address)))
        rb_raise(c_use_after_free_error,
                 "owning document has been freed");
    if (rb_ivar_get(n->document, id_iv_readonly) == Qtrue)
        rb_raise(c_readonly_error,
                 "document is readonly — mutation attempted");
    document_advance_version(n->document);
    st = f_node_type(n->ptr) == NT_ELEMENT
             ? f_elem_set_text(n->ptr, StringValueCStr(content))
             : f_text_set_content(n->ptr, StringValueCStr(content));
    check_status_c(st);
    return content;
}

static VALUE nn_document(VALUE self)
{
    struct native_node *n;
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    return n->document;
}

static VALUE nn_address(VALUE self)
{
    struct native_node *n;
    TypedData_Get_Struct(self, struct native_node, &nn_type, n);
    return ULL2NUM((uint64_t)(uintptr_t)n->ptr);
}

/* ---- Bulk children for BINDING wrappers (TODO.perf/01 tail) ----
 * One C pass: children_ex + binding-class dispatch + ivar set +
 * identity-cache check/store. Returns a Ruby Array of Element/
 * Text/... wrappers — Node#children swaps this in when the ext
 * is loaded. Class constants and FFI::Pointer resolve once at
 * Init; the per-node Ruby frames (wrap/construct/memo/alive)
 * disappear. */
static VALUE c_b_element = Qundef, c_b_text, c_b_comment, c_b_cdata,
             c_b_pi, c_b_entity_ref, c_b_node, c_b_result_text,
             c_b_result_attr,
             c_b_attr, c_ffi_pointer, c_b_document, c_b_freed;
static VALUE c_iteration_scope;
static ID id_ptr_new;

/* Binding classes resolve LAZILY: the init entry can run before the
 * binding's autoload entries load (require "leptris" flow) —
 * rb_path2class at Init time raises for undefined constants. */
static void resolve_binding_classes(void)
{
    if (c_b_element != Qundef)
        return;
    c_b_element = rb_path2class("Leptris::XML::Element");
    c_b_text = rb_path2class("Leptris::XML::Text");
    c_b_comment = rb_path2class("Leptris::XML::Comment");
    c_b_cdata = rb_path2class("Leptris::XML::CDATA");
    c_b_pi = rb_path2class("Leptris::XML::ProcessingInstruction");
    c_b_entity_ref = rb_path2class("Leptris::XML::EntityReference");
    c_b_node = rb_path2class("Leptris::XML::Node");
    c_b_result_text = rb_path2class("Leptris::XML::ResultText");
    c_b_result_attr = rb_path2class("Leptris::XML::ResultAttr");
    c_ffi_pointer = rb_path2class("FFI::Pointer");
    c_b_attr = rb_path2class("Leptris::XML::Attr");
    c_b_document = rb_path2class("Leptris::XML::Document");
    c_b_freed = rb_path2class("Leptris::XML::Document::Freed");
    c_iteration_scope = rb_path2class("Leptris::XML::IterationScope");
    c_leptris_error = rb_path2class("Leptris::XML::Error");
    id_ptr_new = rb_intern("new");
    rb_gc_register_mark_object(c_b_element);
    rb_gc_register_mark_object(c_b_text);
    rb_gc_register_mark_object(c_b_comment);
    rb_gc_register_mark_object(c_b_cdata);
    rb_gc_register_mark_object(c_b_pi);
    rb_gc_register_mark_object(c_b_entity_ref);
    rb_gc_register_mark_object(c_b_node);
    rb_gc_register_mark_object(c_b_result_text);
    rb_gc_register_mark_object(c_b_result_attr);
    rb_gc_register_mark_object(c_ffi_pointer);
    rb_gc_register_mark_object(c_b_attr);
    rb_gc_register_mark_object(c_b_document);
    rb_gc_register_mark_object(c_b_freed);
    rb_gc_register_mark_object(c_iteration_scope);
    rb_gc_register_mark_object(c_leptris_error);
}

static VALUE binding_klass_for(int kind)
{
    switch (kind) {
    case 0: return c_b_element;
    case 1: return c_b_text;
    case 2: return c_b_comment;
    case 3: return c_b_cdata;
    case 4: return c_b_pi;
    case 10: return c_b_entity_ref; /* #212 / upstream #1094 */
    default: return c_b_node;
    }
}

static VALUE bulk_children_impl(VALUE document, VALUE parent_addr,
                                int elements_only)
{
    void **buf;
    int *kinds;
    int count, i;
    VALUE cache, out;

    count = fetch_children_two_call((void *)(uintptr_t)NUM2ULL(parent_addr),
                                    &buf, &kinds);
    if (count <= 0) {
        ruby_xfree(buf);
        ruby_xfree(kinds);
        return rb_ary_new2(0);
    }

    cache = binding_cache_of(document);
    out = rb_ary_new2(elements_only ? 8 : count);
    for (i = 0; i < count; i++) {
        VALUE key, node;
        if (elements_only && kinds[i] != 0)
            continue;
        key = ULL2NUM((uint64_t)(uintptr_t)buf[i]);
        node = rb_hash_aref(cache, key);
        if (NIL_P(node)) {
            node = rb_obj_alloc(binding_klass_for(kinds[i]));
            rb_iv_set(node, "@c_address", key);
            rb_iv_set(node, "@document", document);
            rb_iv_set(node, "@parent", Qnil);
            /* TODO.perf/25: scope-aware stamps — the IterationScope
             * flows through here as "document" for iterparse
             * elements; those stay memo-exempt and FFI-mutating,
             * but address-based reads are cache-free and safe. */
            if (rb_obj_class(document) == c_iteration_scope) {
                rb_iv_set(node, "@structure_memoizable", Qfalse);
                rb_iv_set(node, "@native_fast", Qfalse);
                rb_iv_set(node, "@pub_document", Qnil);
            } else {
                rb_iv_set(node, "@structure_memoizable", Qtrue);
                rb_iv_set(node, "@native_fast", Qtrue);
                rb_iv_set(node, "@pub_document", document);
            }
            rb_iv_set(node, "@addr_reads_fast", Qtrue);
            rb_iv_set(node, "@node_type", INT2FIX(kinds[i]));
            rb_hash_aset(cache, key, node);
        }
        rb_ary_push(out, node);
    }
    ruby_xfree(buf);
    ruby_xfree(kinds);
    return out;
}

static VALUE nf_bulk_children(VALUE self, VALUE document, VALUE parent_addr)
{
    (void)self;
    resolve_binding_classes();
    return bulk_children_impl(document, parent_addr, 0);
}

static VALUE nf_bulk_element_children(VALUE self, VALUE document,
                                      VALUE parent_addr)
{
    (void)self;
    resolve_binding_classes();
    return bulk_children_impl(document, parent_addr, 1);
}

/* ---- Bulk XPath result materialization (TODO.perf/03) ----------
 * One C pass over leptris_xpath_result_get_nodes_ex: binding-class
 * dispatch (XPATH_NODE space: 0 element, 1 attribute, 2 text,
 * 3 other), value capture for synthetic text/attribute items
 * while the result handle is alive, identity-cache check/store
 * for elements. Returns the Ruby Array. */
static VALUE m_native_sentinel; /* module object = fallback marker */
static VALUE materialize_xp_entry(VALUE document, VALUE cache,
                                  void *result, void *ptr, int kind,
                                  int idx);
static VALUE binding_klass_for(int kind);
static VALUE c_iteration_scope;

static VALUE bulk_xpath_array(VALUE document, void *result);

static VALUE nf_bulk_xpath(VALUE self, VALUE document, VALUE result_ptr_val)
{
    void *result = (void *)(uintptr_t)NUM2ULL(result_ptr_val);
    VALUE out;
    long i, n;

    (void)self;
    out = bulk_xpath_array(document, result);
    /* leptris-ruby#808: the caller (NodeSet#each) adopts `out` as
     * its materialized array when every row is a finished wrapper.
     * A deferred synthetic kind (m_native_sentinel) or a compacted
     * NULL slot (out shorter than the result count) answers Qnil
     * so the caller runs its per-index Ruby path instead. */
    n = RARRAY_LEN(out);
    if (n != (long)f_xp_count(result))
        return Qnil;
    for (i = 0; i < n; i++) {
        if (rb_ary_entry(out, i) == m_native_sentinel)
            return Qnil;
    }
    return out;
}

/* TODO.perf/22: materialize AND free — the eager xpath path owns
 * the handle lifecycle in C; no Ruby AutoPointer, no finalizer. */
static VALUE nf_materialize_xpath(VALUE self, VALUE document,
                                  VALUE result_ptr_val)
{
    void *result = (void *)(uintptr_t)NUM2ULL(result_ptr_val);
    VALUE out;
    long i, n;

    (void)self;
    out = bulk_xpath_array(document, result);
    n = RARRAY_LEN(out);
    for (i = 0; i < n; i++) {
        if (rb_ary_entry(out, i) == m_native_sentinel) {
            /* Exotic kinds need the Ruby fallback per entry — the
             * caller keeps the handle and goes the lazy path. */
            return Qnil;
        }
    }
    f_xp_free(result);
    return out;
}

static VALUE bulk_xpath_array(VALUE document, void *result)
{
    void **buf;
    int *kinds;
    int count, i;
    VALUE cache, out;

    resolve_binding_classes();
    size_t scount = f_xp_count(result);
    if (scount == 0)
        return rb_ary_new2(0);

    buf = ruby_xmalloc(scount * sizeof(void *));
    kinds = ruby_xmalloc(scount * sizeof(int));
    scount = f_xp_nodes_ex(result, buf, kinds, scount);
    count = (int)scount;
    if (count <= 0) {
        ruby_xfree(buf);
        ruby_xfree(kinds);
        return rb_ary_new2(0);
    }
    cache = binding_cache_of(document);
    out = rb_ary_new2(count);
    for (i = 0; i < count; i++) {
        if (buf[i] == NULL)
            continue;
        rb_ary_push(out, materialize_xp_entry(document, cache, result,
                                              buf[i], kinds[i], i));
    }
    ruby_xfree(buf);
    ruby_xfree(kinds);
    return out;
}

/* Materializes ONE result entry as a binding wrapper (or the
 * module sentinel for the rare kinds the bulk path defers to
 * Ruby). Shared by the bulk materializer (TODO.perf/03) and the
 * at_xpath single-result seam (TODO.perf/16). */
static VALUE materialize_xp_entry(VALUE document, VALUE cache,
                                  void *result, void *ptr, int kind,
                                  int idx)
{
    VALUE node, key;
    const char *s;

    key = ULL2NUM((uint64_t)(uintptr_t)ptr);
    switch (kind) {
    case 0: /* element */
        node = rb_hash_aref(cache, key);
        if (NIL_P(node)) {
            node = rb_obj_alloc(c_b_element);
            rb_iv_set(node, "@c_address", key);
            rb_iv_set(node, "@document", document);
            rb_iv_set(node, "@parent", Qnil);
            rb_iv_set(node, "@structure_memoizable", Qtrue);
            rb_iv_set(node, "@native_fast", Qtrue);
            rb_iv_set(node, "@addr_reads_fast", Qtrue);
            rb_iv_set(node, "@pub_document", document);
            rb_iv_set(node, "@node_type", INT2FIX(0));
            rb_hash_aset(cache, key, node);
        }
        return node;
    case 1: /* synthetic attribute */
        {
            const char *name = f_xp_node_name(result, idx);
            const char *value = f_xp_node_value(result, idx);
            node = rb_obj_alloc(c_b_result_attr);
            rb_iv_set(node, "@c_address", key);
            rb_iv_set(node, "@document", document);
            rb_iv_set(node, "@attr_name",
                      name ? rb_utf8_str_new_cstr(name) : Qnil);
            rb_iv_set(node, "@attr_value",
                      value ? rb_utf8_str_new_cstr(value) : Qnil);
            /* moxml#679: anchor the wrapper on the owner element
             * (identity-cached exactly like case 0) so a prefixed
             * attribute resolves its namespace against in-scope
             * declarations. */
            if (f_xp_node_owner != NULL) {
                void *owner = f_xp_node_owner(result, idx);
                if (owner != NULL) {
                    VALUE okey = ULL2NUM((uint64_t)(uintptr_t)owner);
                    VALUE oparent = rb_hash_aref(cache, okey);
                    if (NIL_P(oparent)) {
                        oparent = rb_obj_alloc(c_b_element);
                        rb_iv_set(oparent, "@c_address", okey);
                        rb_iv_set(oparent, "@document", document);
                        rb_iv_set(oparent, "@parent", Qnil);
                        rb_iv_set(oparent, "@structure_memoizable", Qtrue);
                        rb_iv_set(oparent, "@native_fast", Qtrue);
                        rb_iv_set(oparent, "@addr_reads_fast", Qtrue);
                        rb_iv_set(oparent, "@pub_document", document);
                        rb_iv_set(oparent, "@node_type", INT2FIX(0));
                        rb_hash_aset(cache, okey, oparent);
                    }
                    rb_iv_set(node, "@parent", oparent);
                }
            }
        }
        return node;
    case 2: /* text-kind: synthetic sequence carrier, or a real
             * Text/CDATA node (XPath reports both as TEXT) —
             * dispatch on the node's own type like Node.wrap. */
        {
            int nt = f_node_type(ptr);
            if (nt == 8) { /* NODE_SYNTHETIC_TEXT */
                s = f_xp_node_value(result, idx);
                node = rb_obj_alloc(c_b_result_text);
                rb_iv_set(node, "@c_address", key);
                rb_iv_set(node, "@document", document);
                rb_iv_set(node, "@value",
                          s ? rb_utf8_str_new_cstr(s) : Qnil);
                return node;
            }
            node = rb_hash_aref(cache, key);
            if (NIL_P(node)) {
                node = rb_obj_alloc(binding_klass_for(nt));
                rb_iv_set(node, "@c_address", key);
                rb_iv_set(node, "@document", document);
                rb_iv_set(node, "@parent", Qnil);
                rb_iv_set(node, "@structure_memoizable", Qtrue);
                rb_iv_set(node, "@native_fast", Qtrue);
                rb_iv_set(node, "@addr_reads_fast", Qtrue);
                rb_iv_set(node, "@pub_document", document);
                rb_iv_set(node, "@node_type", INT2FIX(nt));
                rb_hash_aset(cache, key, node);
            }
        }
        return node;
    default: /* other: rare — signal Ruby fallback for this entry */
        return m_native_sentinel;
    }
}

/* ---- xpath result ownership (leptris/leptris#2497) --------------
 * A lazy NodeSet keeps its LeptrisXPathResult alive until GC. The FFI
 * surface does that with FFI::AutoPointer, which mints the pointer
 * object, a Releaser and the finalizer bookkeeping — five objects and a
 * measured ~690 ns per xpath call, the largest single share of the
 * small-document per-query fixed cost. Here the TypedData's data IS the
 * result pointer: one RVALUE, freed in dfree through the dlsym'd
 * leptris_xpath_result_free, no Ruby-level finalizer and no deferred
 * finalization pass. The Ruby side keeps the raw pointer for its FFI
 * reads and holds this handle purely for ownership. */
static void rh_free(void *p)
{
    if (p && f_xp_free)
        f_xp_free(p);
}

static size_t rh_size(const void *p) { (void)p; return 0; }

static const rb_data_type_t rh_type = {
    "Leptris/XML/XPathResult",
    { 0, rh_free, rh_size, },
    0, 0, RUBY_TYPED_FREE_IMMEDIATELY
};

static VALUE c_result_handle;

/* Native.result_handle_wrap(address) -> handle owning that result.
 * Qnil for a NULL address (the caller keeps its empty-set path). */
static VALUE nf_result_handle_wrap(VALUE self, VALUE address)
{
    void *result;

    (void)self;
    result = (void *)(uintptr_t)NUM2ULL(address);
    if (!result)
        return Qnil;
    return TypedData_Wrap_Struct(c_result_handle, &rh_type, result);
}

/* ---- at_xpath single-result seam (TODO.perf/16) ----------------
 * One dispatch for the hottest query shape: type check, entry-0
 * materialization through the bulk machinery, result free.
 * Non-nodeset results return Qundef — the caller keeps the exact
 * Ruby scalar path (and owns the free there). */
static VALUE nf_at_xpath_first(VALUE self, VALUE document,
                               VALUE result_ptr_val)
{
    void *result = (void *)(uintptr_t)NUM2ULL(result_ptr_val);
    void *buf;
    int kind;
    size_t scount;
    VALUE node;

    (void)self;
    resolve_binding_classes();
    if (f_xp_type(result) != 0) /* XPATH_NODESET */
        return m_native_sentinel; /* caller keeps the scalar path */
    scount = f_xp_count(result);
    if (scount == 0) {
        f_xp_free(result);
        return Qnil;
    }
    buf = NULL;
    scount = f_xp_nodes_ex(result, &buf, &kind, 1);
    if (scount == 0 || buf == NULL) {
        f_xp_free(result);
        return Qnil;
    }
    node = materialize_xp_entry(document, binding_cache_of(document),
                                result, buf, kind, 0);
    /* Kinds the bulk materializer defers (comments, PIs, document
     * and namespace nodes) come back as the sentinel; wrap the raw
     * node address here, exactly like nf_result_at does, before the
     * result handle is freed. Returning the sentinel after the free
     * left Ruby re-wrapping a parked result (XPATH_RESULT_CACHED),
     * which reads as an empty string instead of the node. */
    if (node == m_native_sentinel)
        node = wrap_addr_node(document, buf);
    f_xp_free(result);
    return node;
}

/* ---- Bulk XPath rows as registered NativeNodes (#529) ----------
 * The consumer's iterate-every-row lane pays ONE FFI crossing and
 * one Ruby wrapper mint PER result row. This face materializes the
 * whole nodeset in a single call: every real tree node mints
 * through the document's registered wrapper klasses (#340) and the
 * native identity cache — the same mint the walk and create faces
 * use, cache-checked so one address is one Ruby object — so rows
 * arrive already carrying the consumer's contract, with no
 * Ruby-visible per-row call. Entries the consumer-klass path can't
 * represent (synthetic attribute rows, sequence-carrier text,
 * namespaces, unregistered documents) keep the shared per-entry
 * binding materializer, exactly what the eager path minted before.
 * Nodesets free the handle here (TODO.perf/22 eager discipline);
 * non-nodeset results return Qnil UNFREED — the caller keeps the
 * scalar path, whose wrap owns the free. */
static VALUE nf_xpath_result_rows_bulk(int argc, VALUE *argv, VALUE self)
{
    VALUE document, result_addr, mx_context, mx_adapter;
    void *result;
    void **buf;
    int *kinds;
    size_t scount;
    long i, n;
    VALUE cache, out;
    int all_native;

    (void)self;
    resolve_binding_classes();
    /* Optional (context, adapter): when the consumer passes its
     * contract state, every registered-klass row is born primed
     * (@native is the node itself, @context/@adapter written here)
     * and an all-native result extends with BulkIdentityRows —
     * the consumer's per-row wrap prime disappears from the
     * iterate-every-result lane (same triple as nn_create_element). */
    rb_scan_args(argc, argv, "22", &document, &result_addr,
                 &mx_context, &mx_adapter);
    result = (void *)(uintptr_t)NUM2ULL(result_addr);
    if (f_xp_type(result) != 0) /* XPATH_NODESET only */
        return Qnil;

    scount = f_xp_count(result);
    if (scount == 0) {
        f_xp_free(result);
        return rb_ary_new2(0);
    }
    buf = ruby_xmalloc(scount * sizeof(void *));
    kinds = ruby_xmalloc(scount * sizeof(int));
    /* The batch accessor compacts (invalid pointers skip) — n is
     * the row count AND the index space the name/value accessors
     * answer on. */
    scount = f_xp_nodes_ex(result, buf, kinds, scount);
    n = (long)scount;
    out = rb_ary_new_capa(n);
    cache = binding_cache_of(document);
    all_native = !NIL_P(mx_context);
    for (i = 0; i < n; i++) {
        void *ptr = buf[i];
        int tag;
        VALUE node, key;

        if (ptr == NULL)
            continue;
        /* The unified tag space (#477) classifies every entry from
         * the node word itself: 0..5 real tree kinds — the same
         * ints the doc-klass map is indexed by — 6/7/8 synthetic
         * attribute/namespace/text. */
        tag = (int)f_node_type(ptr);
        key = ULL2NUM((uint64_t)(uintptr_t)ptr);
        if (tag >= WS_NODE_ELEMENT && tag <= WS_NODE_DOCTYPE) {
            VALUE mk = doc_klass_for_kind(document, tag);
            if (!NIL_P(mk)) {
                node = rb_hash_aref(native_cache_of(document), key);
                if (NIL_P(node))
                    node = mint_consumer_node(mk, document, ptr);
                if (all_native && !mx_primed_p(node)) {
                    rb_ivar_set(node, id_iv_mx_native, node);
                    rb_ivar_set(node, id_iv_mx_context, mx_context);
                    rb_ivar_set(node, id_iv_mx_adapter, mx_adapter);
                    mx_prime_node(node, mx_context, mx_adapter);
                }
                rb_ary_push(out, node);
                continue;
            }
        }
        all_native = 0;
        node = materialize_xp_entry(document, cache, result, ptr,
                                    kinds[i], (int)i);
        if (node == m_native_sentinel) {
            /* Rare kind the entry materializer defers (namespace
             * rows): mint the plain native twin instead of leaking
             * the module sentinel into consumer-visible rows. */
            node = wrap_new(document, ptr);
        }
        rb_ary_push(out, node);
    }
    ruby_xfree(buf);
    ruby_xfree(kinds);
    f_xp_free(result);
    if (all_native) {
        /* Certificate for the consumer's fast row loop: every row
         * is a born-primed, registered-klass identity native. The
         * module lives in the Ruby layer (native_layer.rb) and may
         * not be loaded on faces used without it — an unresolved
         * mark degrades to the unmarked Array, never an error. */
        if (c_bulk_rows_mark == Qundef) {
            VALUE m_xml = rb_path2class("Leptris::XML");
            c_bulk_rows_mark =
                rb_const_defined_at(m_xml, id_bulk_rows_mark)
                    ? rb_const_get_at(m_xml, id_bulk_rows_mark)
                    : Qnil;
        }
        if (c_bulk_rows_mark != Qnil)
            rb_extend_object(out, c_bulk_rows_mark);
    }
    return out;
}

/* ---- Bulk attribute materialization (TODO.perf/10) ---------------
 * Element#attributes / #keys / #values walk the attribute list
 * one FFI call per row (name + value). One C pass builds the
 * {name => value} hash for the binding. */
static VALUE nf_bulk_attributes(VALUE self, VALUE addr)
{
    void *node = (void *)(uintptr_t)NUM2ULL(addr);
    VALUE hash = rb_hash_new();
    void *attr = f_attr_first(node);

    (void)self;
    while (attr) {
        const char *name = f_attr_name(attr);
        const char *value = f_attr_value(node, attr);
        rb_hash_aset(hash,
                     name ? rb_utf8_str_new_cstr(name) : Qnil,
                     value ? rb_utf8_str_new_cstr(value) : Qnil);
        attr = f_attr_next(attr);
    }
    return hash;
}

/* ---- Binding create via C (TODO.perf/09): one call creates the
 * node AND constructs the binding wrapper (class dispatch, ivars,
 * identity-cache store) — no FFI marshaling, no wrap_fresh path. */
static int set_attr_pair(VALUE key, VALUE value, VALUE data)
{
    void *elem =
        (void *)(uintptr_t)NUM2ULL(rb_ary_entry(data, 0));
    VALUE k = RB_TYPE_P(key, T_STRING) ? key : rb_obj_as_string(key);
    VALUE v = NIL_P(value) ? rb_usascii_str_new(0, 0)
                           : (RB_TYPE_P(value, T_STRING) ? value
                                                         : rb_obj_as_string(value));

    rb_ary_push(rb_ary_entry(data, 1), k);
    rb_ary_push(rb_ary_entry(data, 2), v);
    f_set_attr(elem, RSTRING_PTR(k), RSTRING_PTR(v));
    return ST_CONTINUE;
}

static VALUE nf_create_binding_element(VALUE self, VALUE document,
                                       VALUE name, VALUE attrs)
{
    void *doc = doc_ptr_of(document);
    void *ptr;
    VALUE name_str = StringValue(name);
    VALUE node, cache, key;

    (void)self;
    resolve_binding_classes();
    if (attrs == Qnil ||
        (RB_TYPE_P(attrs, T_HASH) && RHASH_SIZE(attrs) == 0)) {
        ptr = f_elem_create(doc, RSTRING_PTR(name_str));
    } else if (f_elem_new_with_attrs != NULL) {
        /* #1344: element + every attribute in ONE crossing.
         * Duplicate names replace, last wins; NULL values store
         * the empty string — engine semantics, identical to
         * per-pair set_attribute.
         *
         * Iteration goes through keys + aref (no rb_hash_foreach
         * state pointer): every converted key/value is pushed into
         * Ruby arrays BEFORE its pointer enters the C arrays, so
         * temporaries (non-String keys, nil -> "") survive until
         * the engine call returns — no C pointer rides through a
         * boxed VALUE (long is 32-bit on Windows/LLP64; the
         * foreach+boxed-struct shape truncated it and segfaulted
         * the windows CI leg). */
        VALUE keys, names, values;
        const char **np, **vp;
        long cap, i;
        Check_Type(attrs, T_HASH);
        cap = (long)RHASH_SIZE(attrs);
        keys = rb_funcall(attrs, rb_intern("keys"), 0);
        names = rb_ary_new_capa(cap);
        values = rb_ary_new_capa(cap);
        np = ruby_xmalloc(sizeof(char *) * (cap + 1));
        vp = ruby_xmalloc(sizeof(char *) * (cap + 1));
        for (i = 0; i < cap; i++) {
            VALUE k = rb_ary_entry(keys, i);
            VALUE v = rb_hash_aref(attrs, k);
            k = RB_TYPE_P(k, T_STRING) ? k : rb_obj_as_string(k);
            v = NIL_P(v) ? rb_usascii_str_new(0, 0)
                         : (RB_TYPE_P(v, T_STRING) ? v
                                                   : rb_obj_as_string(v));
            rb_ary_push(names, k);
            rb_ary_push(values, v);
            np[i] = RSTRING_PTR(k);
            vp[i] = RSTRING_PTR(v);
        }
        ptr = f_elem_new_with_attrs(doc, RSTRING_PTR(name_str),
                                    np, vp, (size_t)cap);
        ruby_xfree(np);
        ruby_xfree(vp);
    } else {
        /* Older pin: create + per-pair sets (N+1 crossings). */
        VALUE addr = Qnil;
        VALUE anchor;
        Check_Type(attrs, T_HASH);
        anchor = rb_ary_new_capa((long)RHASH_SIZE(attrs));
        ptr = f_elem_create(doc, RSTRING_PTR(name_str));
        if (!ptr)
            return Qnil;
        addr = ULL2NUM((uint64_t)(uintptr_t)ptr);
        rb_hash_foreach(attrs, set_attr_pair,
                        rb_ary_new3(3, addr, anchor,
                                    rb_ary_new_capa(0)));
    }
    if (!ptr)
        return Qnil; /* caller raises with the error channel */
    node = rb_obj_alloc(c_b_element);
    rb_iv_set(node, "@c_address",
              ULL2NUM((uint64_t)(uintptr_t)ptr));
    rb_iv_set(node, "@document", document);
    rb_iv_set(node, "@parent", Qnil);
    rb_iv_set(node, "@structure_memoizable", Qtrue);
    rb_iv_set(node, "@native_fast", Qtrue);
    rb_iv_set(node, "@pub_document", document);
    rb_iv_set(node, "@addr_reads_fast", Qtrue);
    rb_iv_set(node, "@node_type", INT2FIX(0));
    cache = binding_cache_of(document);
    key = ULL2NUM((uint64_t)(uintptr_t)ptr);
    rb_hash_aset(cache, key, node);
    return node;
}

static VALUE nf_create_binding_text(VALUE self, VALUE document,
                                    VALUE content)
{
    void *doc = doc_ptr_of(document);
    void *ptr = f_text_create(doc, RSTRING_PTR(StringValue(content)));
    VALUE node, cache, key;

    (void)self;
    resolve_binding_classes();
    if (!ptr)
        return Qnil;
    node = rb_obj_alloc(c_b_text);
    rb_iv_set(node, "@c_address",
              ULL2NUM((uint64_t)(uintptr_t)ptr));
    rb_iv_set(node, "@document", document);
    rb_iv_set(node, "@parent", Qnil);
    rb_iv_set(node, "@structure_memoizable", Qtrue);
    rb_iv_set(node, "@native_fast", Qtrue);
    rb_iv_set(node, "@pub_document", document);
    rb_iv_set(node, "@addr_reads_fast", Qtrue);
    rb_iv_set(node, "@node_type", INT2FIX(1));
    cache = binding_cache_of(document);
    key = ULL2NUM((uint64_t)(uintptr_t)ptr);
    rb_hash_aset(cache, key, node);
    return node;
}

/* ---- Bulk attribute FACES (TODO.perf/10): {name => Attr} with
 * the values hash beside it — the exact shapes Element#attributes
 * memoizes, built in one walk. Attr is a value object
 * (name/value/element ivars; c_handle optional). */

static ID id_iv_name, id_iv_value, id_iv_element;

static VALUE nf_bulk_attr_faces(VALUE self, VALUE addr, VALUE element)
{
    void *node = (void *)(uintptr_t)NUM2ULL(addr);
    VALUE faces = rb_hash_new();
    VALUE values = rb_hash_new();
    void *attr;

    (void)self;
    /* leptris#1712: same non-element guard as nn_attributes. */
    if (f_node_type(node) != WS_NODE_ELEMENT)
        return rb_assoc_new(faces, values);
    resolve_binding_classes();
    attr = f_attr_first(node);
    while (attr) {
        const char *name = f_attr_name(attr);
        const char *value = f_attr_value(node, attr);
        VALUE k = name ? rb_utf8_str_new_cstr(name) : Qnil;
        VALUE v = value ? rb_utf8_str_new_cstr(value) : Qnil;
        VALUE a = rb_obj_alloc(c_b_attr);
        rb_iv_set(a, "@name", k);
        rb_iv_set(a, "@value", v);
        rb_iv_set(a, "@element", element);
        rb_iv_set(a, "@c_handle", ULL2NUM((uint64_t)(uintptr_t)attr));
        rb_hash_aset(faces, k, a);
        rb_hash_aset(values, k, v);
        attr = f_attr_next(attr);
    }
    return rb_assoc_new(faces, values);
}

/* ---- Ext-bound serialization (TODO.perf/04) ---------------------
 * The whole sized-buffer cycle in C: build SerializeOptions on
 * the stack, call (buf, cap, NULL status, opts), grow if needed,
 * return a UTF-8 String. No FFI marshaling, no Ruby buffer
 * management per to_xml call. */
struct serialize_opts {
    int indent;
    int xml_declaration;
    const char *encoding;
};

/* Per-Ractor grow-only scratch for the serialization fast paths
 * (#2420). A process-global buffer is a data race once two Ractors
 * (each with its own GVL) serialize concurrently; the scratch lives
 * in Ruby's ractor-local storage instead — one struct per Ractor,
 * allocated on first use and freed when the Ractor dies. */
struct native_scratch {
    char *ser_buf;
    size_t ser_cap;
    char *inner_buf;
    size_t inner_cap;
    /* Ractor-local serialize generation epoch (leptris-ruby#808):
     * bumped by moxml through Native.bump_serialize_epoch whenever a
     * document's entity-marker state can move; read by the C hot
     * children path to retire inherited document stamps. */
    unsigned long serialize_epoch;
};

static rb_ractor_local_key_t native_scratch_key;

static void native_scratch_free(void *ptr)
{
    struct native_scratch *s = ptr;
    if (!s) return;
    if (s->ser_buf) ruby_xfree(s->ser_buf);
    if (s->inner_buf) ruby_xfree(s->inner_buf);
    ruby_xfree(s);
}

static const struct rb_ractor_local_storage_type native_scratch_type = {
    NULL, native_scratch_free
};

static struct native_scratch *native_scratch(void)
{
    struct native_scratch *s =
        rb_ractor_local_storage_ptr(native_scratch_key);
    if (!s) {
        s = ruby_xmalloc(sizeof(*s));
        memset(s, 0, sizeof(*s));
        rb_ractor_local_storage_ptr_set(native_scratch_key, s);
    }
    return s;
}

static unsigned long serialize_epoch(void)
{
    return native_scratch()->serialize_epoch;
}

static VALUE nf_serialize_epoch(VALUE self)
{
    (void)self;
    return ULONG2NUM(serialize_epoch());
}

static VALUE nf_bump_serialize_epoch(VALUE self)
{
    (void)self;
    return ULONG2NUM(++native_scratch()->serialize_epoch);
}

static VALUE fast_serialize(serialize_into_fn fn, void *node,
                            int indent, int xml_declaration,
                            VALUE encoding)
{
    struct serialize_opts opts;
    struct native_scratch *sc = native_scratch();
    char stack_buf[4096];
    size_t needed;

    char *probe;
    size_t probe_cap;

    opts.indent = indent;
    opts.xml_declaration = xml_declaration;
    /* The Ruby string's bytes stay valid across the synchronous
     * engine call (TODO.perf/36). */
    opts.encoding = NIL_P(encoding)
                        ? NULL
                        : StringValueCStr(encoding);
    /* Probe the largest buffer we own: a big scratch from a prior
     * call usually fits (single serialization); cold calls start
     * on the stack buffer. */
    if (sc->ser_cap > sizeof(stack_buf)) {
        probe = sc->ser_buf;
        probe_cap = sc->ser_cap;
    } else {
        probe = stack_buf;
        probe_cap = sizeof(stack_buf);
    }
    needed = fn(node, probe, probe_cap, NULL, &opts);
    if (needed == 0)
        return rb_utf8_str_new_cstr("");
    if (needed <= probe_cap)
        return rb_utf8_str_new(probe, needed - 1);
    if (needed > sc->ser_cap) {
        sc->ser_buf = ruby_xrealloc(sc->ser_buf, needed);
        sc->ser_cap = needed;
    }
    needed = fn(node, sc->ser_buf, sc->ser_cap, NULL, &opts);
    return needed > 0 ? rb_utf8_str_new(sc->ser_buf, needed - 1)
                      : rb_utf8_str_new_cstr("");
}

/* rb_utf8_str_new_cstr may raise; the engine allocation remains owned
 * until the ensure callback runs on either return or exception. */
struct document_xml_result {
    char *xml;
};

static VALUE document_xml_string(VALUE arg)
{
    struct document_xml_result *result = (void *)(uintptr_t)arg;
    return rb_utf8_str_new_cstr(result->xml);
}

static VALUE document_xml_free(VALUE arg)
{
    struct document_xml_result *result = (void *)(uintptr_t)arg;
    f_free_str(result->xml);
    return Qnil;
}

static VALUE nf_fast_document_xml(VALUE self, VALUE addr,
                                  VALUE indent, VALUE decl,
                                  VALUE encoding)
{
    /* Prefix of LeptrisSerializeExtOptions through html_method.
     * Pass its size so later engine fields remain at their defaults. */
    struct {
        int indent_text;
        const char *indent_unit;
        int expand_empty;
        int html_method;
    } ext = {0, NULL, 0, -1};
    struct serialize_opts opts;
    struct document_xml_result result;

    (void)self;
    opts.indent = NUM2INT(indent);
    opts.xml_declaration = RTEST(decl) ? 1 : 0;
    opts.encoding = NIL_P(encoding) ? NULL : StringValueCStr(encoding);
    /* HTML documents default to HTML output in the generic entry.
     * This XML face forces XML without changing the document's mode. */
    result.xml = f_doc_serialize_xml((void *)(uintptr_t)NUM2ULL(addr),
                                    &opts, &ext, sizeof(ext));
    if (!result.xml)
        return rb_utf8_str_new_cstr("");
    return rb_ensure(document_xml_string, (VALUE)(uintptr_t)&result,
                     document_xml_free, (VALUE)(uintptr_t)&result);
}

static VALUE nf_fast_element_xml(VALUE self, VALUE addr,
                                 VALUE indent, VALUE decl,
                                 VALUE encoding)
{
    (void)self;
    return fast_serialize(f_elem_serialize,
                          (void *)(uintptr_t)NUM2ULL(addr),
                          NUM2INT(indent), RTEST(decl) ? 1 : 0,
                          encoding);
}

/* ---- Bulk hydration walker (TODO.perf/38, #230) -----------------
 * Pre-order walk that materializes one Hash per element node
 * (kind, name, prefix, uri, attrs as Array<[name,value]>, text,
 * depth, line) and yields it to a Ruby Proc (walk_subtree) or
 * collects it into an Array (snapshot). No per-node Node wrapper
 * construction — the consumer iterates rows and builds their
 * typed objects directly. */
/* Node kinds (mirror types.h). Documented in descriptor comment. */
#define WS_NODE_ELEMENT 0
#define WS_NODE_TEXT 1
#define WS_NODE_COMMENT 2
#define WS_NODE_CDATA 3
#define WS_NODE_PI 4
#define WS_NODE_DOCTYPE 5

static VALUE build_element_row(VALUE doc, void *elem, int depth)
{
    VALUE row = rb_hash_new();
    rb_hash_aset(row, ID2SYM(rb_intern("kind")),
                 rb_utf8_str_new_cstr("element"));
    const char *name = f_elem_name(elem);
    rb_hash_aset(row, ID2SYM(rb_intern("name")),
                 name ? rb_utf8_str_new_cstr(name) : Qnil);
    rb_hash_aset(row, ID2SYM(rb_intern("prefix")),
                 f_elem_prefix(elem) ? rb_utf8_str_new_cstr(f_elem_prefix(elem)) : Qnil);
    rb_hash_aset(row, ID2SYM(rb_intern("uri")),
                 f_elem_ns(elem) ? rb_utf8_str_new_cstr(f_elem_ns(elem)) : Qnil);
    /* attrs: name/value pairs as Array<[name, value]>. */
    VALUE attrs = rb_ary_new();
    void *a = f_attr_first(elem);
    while (a) {
        VALUE pair = rb_ary_new_capa(2);
        const char *an = f_attr_name(a);
        const char *av = f_attr_value(elem, a);
        rb_ary_push(pair, an ? rb_utf8_str_new_cstr(an) : Qnil);
        rb_ary_push(pair, av ? rb_utf8_str_new_cstr(av) : Qnil);
        rb_ary_push(attrs, pair);
        a = f_attr_next(a);
    }
    rb_hash_aset(row, ID2SYM(rb_intern("attrs")), attrs);
    /* text: first text-child content (moxml-style common case). */
    void *c = f_first_child(elem);
    VALUE text = Qnil;
    while (c) {
        if (f_node_type(c) == WS_NODE_TEXT) {
            const char *t = f_text_content(c);
            text = t ? rb_utf8_str_new_cstr(t) : Qnil;
            break;
        }
        c = f_next_sibling(c);
    }
    rb_hash_aset(row, ID2SYM(rb_intern("text")), text);
    rb_hash_aset(row, ID2SYM(rb_intern("depth")), INT2NUM(depth));
    return row;
}

static VALUE build_text_row(int kind, int depth, const char *t)
{
    VALUE row = rb_hash_new();
    rb_hash_aset(row, ID2SYM(rb_intern("kind")),
                 rb_utf8_str_new_cstr(kind == WS_NODE_TEXT ? "text"
                                    : kind == WS_NODE_COMMENT ? "comment"
                                    : kind == WS_NODE_CDATA ? "cdata" : "other"));
    rb_hash_aset(row, ID2SYM(rb_intern("text")),
                 t ? rb_utf8_str_new_cstr(t) : Qnil);
    rb_hash_aset(row, ID2SYM(rb_intern("depth")), INT2NUM(depth));
    return row;
}

static void yield_or_collect_row(VALUE out_or_block, VALUE row, int collect)
{
    if (collect) {
        rb_ary_push(out_or_block, row);
    } else {
        rb_funcall(out_or_block, rb_intern("call"), 1, row);
    }
}

static void walk_subtree_impl(VALUE doc, void *node, int depth, VALUE out_or_block, int collect)
{
    int kind = f_node_type(node);
    if (kind == WS_NODE_ELEMENT) {
        void *c;
        yield_or_collect_row(out_or_block, build_element_row(doc, node, depth), collect);
        c = f_first_child(node);
        while (c) {
            walk_subtree_impl(doc, c, depth + 1, out_or_block, collect);
            c = f_next_sibling(c);
        }
    } else if (kind == WS_NODE_DOCTYPE || kind == 9 /* DOCUMENT */) {
        void *dc = f_first_child(node);
        while (dc) {
            walk_subtree_impl(doc, dc, depth, out_or_block, collect);
            dc = f_next_sibling(dc);
        }
    } else if (kind == WS_NODE_TEXT || kind == WS_NODE_COMMENT ||
               kind == WS_NODE_CDATA || kind == WS_NODE_PI) {
        const char *t = NULL;
        if (kind == WS_NODE_TEXT)
            t = f_text_content(node);
        else if (kind == WS_NODE_COMMENT)
            t = f_comment_content(node);
        else if (kind == WS_NODE_CDATA)
            t = f_cdata_content(node);
        else if (kind == WS_NODE_PI)
            t = f_pi_data(node);
        yield_or_collect_row(out_or_block, build_text_row(kind, depth, t), collect);
    }
}

static VALUE nf_snapshot_subtree(VALUE self, VALUE document, VALUE addr)
{
    VALUE out = rb_ary_new();
    walk_subtree_impl(document, (void *)(uintptr_t)NUM2ULL(addr), 0, out, 1);
    return out;
}

/* ---- Lean plan rows (lutaml/moxml#249 plan layer) ----------------
 * Elements only, one 4-tuple per element: [name, attrs_flat, text,
 * depth] — no Hash per row, no text/comment rows, attr and element
 * NAMES interned (shared frozen fstrings: names repeat across the
 * document, so repeat reads allocate zero). Pre-order, depth 0 at
 * the addressed node. */
static void walk_rows_impl(void *node, int depth, VALUE out)
{
    if (f_node_type(node) == WS_NODE_ELEMENT) {
        VALUE row = rb_ary_new_capa(4);
        VALUE attrs;
        const char *name = f_elem_name(node);
        const char *an;
        const char *av;
        void *a;
        void *c;

        rb_ary_store(row, 0, name ? rb_enc_interned_str(name, strlen(name),
                                                     rb_utf8_encoding())
                                  : Qnil);
        attrs = rb_ary_new();
        for (a = f_attr_first(node); a; a = f_attr_next(a)) {
            an = f_attr_name(a);
            av = f_attr_value(node, a);
            rb_ary_push(attrs, an ? rb_enc_interned_str(an, strlen(an),
                                                         rb_utf8_encoding())
                                  : Qnil);
            rb_ary_push(attrs, av ? rb_utf8_str_new_cstr(av) : Qnil);
        }
        rb_ary_store(row, 1, attrs);
        for (c = f_first_child(node); c; c = f_next_sibling(c)) {
            if (f_node_type(c) == WS_NODE_TEXT) {
                const char *t = f_text_content(c);
                rb_ary_store(row, 2, t ? rb_utf8_str_new_cstr(t) : Qnil);
                break;
            }
        }
        rb_ary_store(row, 3, INT2NUM(depth));
        rb_ary_push(out, row);

        for (c = f_first_child(node); c; c = f_next_sibling(c)) {
            walk_rows_impl(c, depth + 1, out);
        }
    } else if (f_node_type(node) == WS_NODE_DOCTYPE || f_node_type(node) == 9) {
        void *dc = f_first_child(node);
        while (dc) {
            walk_rows_impl(dc, depth, out);
            dc = f_next_sibling(dc);
        }
    }
}

/* ---- Attribute pairs (leptris-ruby#278) --------------------------
 * Read-only attribute listing as a flat [name, value, ...] array —
 * names interned (they repeat across documents), values fresh
 * UTF-8 strings, document order, duplicates included, NO Attr
 * objects minted. One crossing per element; the walk-hot shape for
 * consumers that only read name/value. Mutation and per-attribute
 * namespace resolution stay on attribute_nodes. */
static VALUE nf_attribute_pairs(VALUE self, VALUE document, VALUE addr)
{
    (void)self;
    void *node = (void *)(uintptr_t)NUM2ULL(addr);
    /* Shape (b) cache-first (leptris-ruby#631): the subtree prime
     * hydrates the flat pairs array per element — when the
     * address-keyed wrapper exists and its memo matches the
     * document version, the answer IS the memo (zero crossings,
     * the same object identity on repeat reads). */
    if (document != Qnil) {
        VALUE key = ULL2NUM((uint64_t)(uintptr_t)node);
        VALUE w = rb_hash_aref(native_cache_of(document), key);
        if (!NIL_P(w) &&
            rb_typeddata_is_kind_of(w, &nn_type)) {
            struct native_node *cn;
            TypedData_Get_Struct(w, struct native_node, &nn_type, cn);
            if (cn->document != Qnil && cn->attrs_val != Qnil &&
                cn->attrs_ver ==
                    rb_ivar_get(cn->document, id_iv_version))
                return cn->attrs_val;
        }
    }
    VALUE out = rb_ary_new();
    if (f_node_type(node) != WS_NODE_ELEMENT) return out;

    /* Engine one-call export (leptris 1.9.216, leptris-ruby#1254):
     * total → caller-allocated parallel arrays → one copy pass.
     * Two crossings per element regardless of attribute count,
     * vs 4 accessors per attribute on the walk shape. */
    size_t total = f_attr_pairs(node, NULL, NULL, NULL, 0);
    if (total == 0) return out;
    const char **names = ALLOC_N(const char *, total);
    const char **values = ALLOC_N(const char *, total);
    size_t n = f_attr_pairs(node, names, values, NULL, total);
    out = rb_ary_new_capa(2 * n);
    for (size_t i = 0; i < n; i++) {
        rb_ary_push(out, names[i]
                             ? rb_enc_interned_str(names[i], strlen(names[i]),
                                                   rb_utf8_encoding())
                             : Qnil);
        rb_ary_push(out, values[i] ? rb_utf8_str_new_cstr(values[i]) : Qnil);
    }
    xfree(names);
    xfree(values);
    /* Shape (b) write-back: when the address-keyed wrapper exists,
     * the captured array lands in its memo — the next read (or any
     * consumer reading the same address again) answers from it
     * until the version moves. */
    if (document != Qnil && out != Qnil) {
        VALUE key = ULL2NUM((uint64_t)(uintptr_t)node);
        VALUE w = rb_hash_aref(native_cache_of(document), key);
        if (!NIL_P(w) && rb_typeddata_is_kind_of(w, &nn_type)) {
            struct native_node *cn;
            TypedData_Get_Struct(w, struct native_node, &nn_type, cn);
            if (cn->document != Qnil)
                rb_ivar_get(cn->document, id_iv_version);
            cn->attrs_val = out;
            cn->attrs_ver = rb_ivar_get(cn->document, id_iv_version);
        }
    }
    return out;
}

static VALUE nf_snapshot_rows(VALUE self, VALUE document, VALUE addr)
{
    (void)self;
    (void)document;
    VALUE out = rb_ary_new();
    walk_rows_impl((void *)(uintptr_t)NUM2ULL(addr), 0, out);
    return out;
}

/* ---- Columnar preorder walk (leptris-ruby#527) -------------------
 * The moxml cold walk crossed the boundary once per element
 * (children_read + name_read per node, ~23% of cold-walk
 * samples). walk_columnar returns a WHOLE subtree's walk data in
 * ONE crossing: [names, handles, depths] — three parallel arrays,
 * preorder, the addressed node at depth 0.
 *
 * names: interned (frozen, shared) fstrings for elements, nil for
 * the child kinds with no name (text/comment/cdata/pi) — the same
 * discipline as nn_name, so repeat names allocate zero.
 * handles: NativeNodes (TypedData path) minted through the
 * doc-klass map (#340) when the document registered wrapper
 * klasses, else the kind-resolved NativeNode subclasses — every
 * mint lands in the document's native-cache identity, so handles
 * here ARE the children_read/visit wrappers and re-walks return
 * identical objects.
 * depths: root-relative ints; document/doctype receivers walk
 * their children at depth 0 (same entry rule as snapshot_rows). */
static VALUE columnar_node_for(VALUE document, VALUE owner_klass,
                               void *ptr, int kind)
{
    VALUE key = ULL2NUM((uint64_t)(uintptr_t)ptr);
    VALUE cache = native_cache_of(document);
    VALUE node = rb_hash_aref(cache, key);
    struct native_node *n;

    if (!NIL_P(node)) return node;
    VALUE mk = doc_klass_for_kind(document, kind);
    if (!NIL_P(mk))
        return mint_consumer_node(mk, document, ptr);
    node = nn_allocate(klass_for_kind(owner_klass, kind));
    TypedData_Get_Struct(node, struct native_node, &nn_type, n);
    n->ptr = ptr;
    n->document = document;
    rb_hash_aset(cache, key, node);
    return node;
}

static void walk_columnar_impl(VALUE document, VALUE owner_klass,
                               void *node, int depth, VALUE names,
                               VALUE handles, VALUE depths)
{
    int kind = f_node_type(node);
    void *c;

    if (kind == WS_NODE_ELEMENT) {
        const char *name = f_elem_name(node);
        rb_ary_push(names, name
                               ? rb_enc_interned_str(name, strlen(name),
                                                     rb_utf8_encoding())
                               : Qnil);
        rb_ary_push(handles, columnar_node_for(document, owner_klass,
                                               node, kind));
        rb_ary_push(depths, INT2NUM(depth));
        for (c = f_first_child(node); c; c = f_next_sibling(c)) {
            walk_columnar_impl(document, owner_klass, c, depth + 1,
                               names, handles, depths);
        }
    } else if (kind == WS_NODE_TEXT || kind == WS_NODE_COMMENT ||
               kind == WS_NODE_CDATA || kind == WS_NODE_PI) {
        rb_ary_push(names, Qnil);
        rb_ary_push(handles, columnar_node_for(document, owner_klass,
                                               node, kind));
        rb_ary_push(depths, INT2NUM(depth));
    } else if (kind == WS_NODE_DOCTYPE || kind == 9 /* DOCUMENT */) {
        for (c = f_first_child(node); c; c = f_next_sibling(c)) {
            walk_columnar_impl(document, owner_klass, c, depth,
                               names, handles, depths);
        }
    }
}

/* ---- Subtree memo priming (leptris-ruby#530) ---------------------
 * Registered-consumer documents (the #340 doc-klass map — moxml's
 * mint registration) walk whole subtrees top-down, so the FIRST
 * cold children_read fills every ELEMENT's name + children read
 * memos in ONE crossing, reusing the walk_columnar machinery and
 * minting through columnar_node_for (native-cache identity — the
 * primed wrappers ARE the answers later reads hand back). Memos
 * are version-stamped like the content memo: any mutation bumps
 * @version and retires them subtree-wide.
 *
 * Conservative by construction: only ELEMENT descendants get their
 * memos filled here (the one kind whose f_first_child chain IS its
 * children list, the #527 contract); leaf and shell kinds keep the
 * per-node fetch, which memo-stores the same way. The receiver's
 * own name memo is left to nn_name (one node, once). */
static VALUE nn_prime_children_of(VALUE document, VALUE owner_klass,
                                  void *node, VALUE ver)
{
    VALUE out = rb_ary_new();
    void *c;

    for (c = f_first_child(node); c; c = f_next_sibling(c)) {
        int kind = f_node_type(c);
        VALUE wrapper = columnar_node_for(document, owner_klass, c, kind);
        struct native_node *nn;

        TypedData_Get_Struct(wrapper, struct native_node, &nn_type, nn);
        if (kind == WS_NODE_ELEMENT) {
            const char *name = f_elem_name(c);
            nn->name_val = name ? rb_enc_interned_str(name, strlen(name),
                                                      rb_utf8_encoding())
                                : Qnil;
            nn->name_ver = ver;
            /* leptris-ruby#808: the attribute packet is NOT hydrated
             * here. A cold walk that never lists an element's pairs
             * (walk+read / children recursion read names, text and
             * children only) paid the pairs crossing plus every
             * value string per element ahead of any read. The pairs
             * face (nf_attribute_pairs) keeps the cache-first read
             * and its shape (b) write-back, so a consumer that DOES
             * list pairs hydrates on first read and repeats stay
             * memo-served — the memo lands the first time it is
             * asked for, not for every element of the subtree. */
            nn->children_val = nn_prime_children_of(document, owner_klass,
                                                    c, ver);
            nn->children_ver = ver;
        }
        /* Leaf kinds (text/comment/cdata/pi): nothing is hydrated here
         * (#808) — the walk skips non-elements, and nn_name / nn_content
         * compute and memo-store the exact same values on the first
         * read that asks for them. */
        rb_ary_push(out, wrapper);
    }
    return out;
}

/* Element-children subtree prime (leptris-ruby#2608): the
 * element-only counterpart of nn_prime_children_of. ONE traversal of
 * the subtree fills every element descendant's name memo and
 * element-children memo (elems_val/elems_ver) directly — non-element
 * children are skipped by construction, so a cold `.elements` walk
 * mints only element wrappers and builds one array per element, with
 * no per-node engine crossing and no re-filter of a full children
 * list. Minting goes through columnar_node_for (native-cache
 * identity). Version-stamped like the children memo: any mutation
 * bumps @version and retires the array subtree-wide. Returns the
 * element-only child list of `node`; the caller memo-stores it on the
 * receiver. */
static VALUE nn_prime_elements_of(VALUE document, VALUE owner_klass,
                                  void *node, VALUE ver)
{
    VALUE out = rb_ary_new();
    void *c;

    for (c = f_first_child(node); c; c = f_next_sibling(c)) {
        VALUE wrapper;
        struct native_node *nn;
        const char *name;

        if (f_node_type(c) != WS_NODE_ELEMENT)
            continue;
        wrapper = columnar_node_for(document, owner_klass, c,
                                    WS_NODE_ELEMENT);
        TypedData_Get_Struct(wrapper, struct native_node, &nn_type, nn);
        name = f_elem_name(c);
        nn->name_val = name ? rb_enc_interned_str(name, strlen(name),
                                                  rb_utf8_encoding())
                            : Qnil;
        nn->name_ver = ver;
        nn->elems_val = nn_prime_elements_of(document, owner_klass, c, ver);
        nn->elems_ver = ver;
        rb_ary_push(out, wrapper);
    }
    return out;
}

static VALUE nf_walk_columnar(VALUE self, VALUE root)
{
    struct native_node *n;
    VALUE names, handles, depths;
    (void)self;
    TypedData_Get_Struct(root, struct native_node, &nn_type, n);
    names = rb_ary_new();
    handles = rb_ary_new();
    depths = rb_ary_new();
    walk_columnar_impl(n->document, rb_obj_class(root), n->ptr, 0,
                       names, handles, depths);
    return rb_ary_new3(3, names, handles, depths);
}

/* ---- Raw-address columnar walk (leptris-ruby#587) ----------------
 * The identity-free read lane: the preorder/depths contract of
 * walk_columnar (#527), but the handles lane carries RAW NODE
 * ADDRESSES as Integers instead of minted NativeNodes — addresses
 * are immediates in CRuby, so a whole-subtree read walk allocates
 * nothing per node beyond the three arrays, mints nothing, and
 * writes nothing into the per-document identity cache. Names are
 * interned fstrings exactly as walk_columnar produces them.
 *
 * Read-only consumers resolve everything through the address-keyed
 * faces (fast_name, fast_element_text, attribute_pairs, ...). A
 * consumer that later needs a mutable, identity-backed handle
 * mints it through the normal wrap path — the write lane is
 * unchanged. This is the shadow-binding read half: Ruby objects
 * exist only where the consumer holds state, never per visited
 * node. */
/* #603 ask 1: the walk carries a fourth kinds column — the
 * f_node_type ints (0 element, 1 text, 2 comment, 3 cdata, 4 pi) —
 * so a token-backed consumer classifies the nil-name rows without
 * a second children_addrs crossing per parent. */
static void walk_addresses_impl(void *node, int depth, VALUE names,
                                VALUE addrs, VALUE depths, VALUE kinds)
{
    int kind = f_node_type(node);
    void *c;

    if (kind == WS_NODE_ELEMENT) {
        const char *name = f_elem_name(node);
        rb_ary_push(names, name
                               ? rb_enc_interned_str(name, strlen(name),
                                                     rb_utf8_encoding())
                               : Qnil);
        rb_ary_push(addrs, ULL2NUM((uint64_t)(uintptr_t)node));
        rb_ary_push(depths, INT2NUM(depth));
        rb_ary_push(kinds, INT2NUM(kind));
        for (c = f_first_child(node); c; c = f_next_sibling(c)) {
            walk_addresses_impl(c, depth + 1, names, addrs, depths, kinds);
        }
    } else if (kind == WS_NODE_TEXT || kind == WS_NODE_COMMENT ||
               kind == WS_NODE_CDATA || kind == WS_NODE_PI) {
        rb_ary_push(names, Qnil);
        rb_ary_push(addrs, ULL2NUM((uint64_t)(uintptr_t)node));
        rb_ary_push(depths, INT2NUM(depth));
        rb_ary_push(kinds, INT2NUM(kind));
    } else if (kind == WS_NODE_DOCTYPE || kind == 9 /* DOCUMENT */) {
        for (c = f_first_child(node); c; c = f_next_sibling(c)) {
            walk_addresses_impl(c, depth, names, addrs, depths, kinds);
        }
    }
}

static VALUE nf_walk_addresses(VALUE self, VALUE root)
{
    struct native_node *n;
    VALUE names, addrs, depths, kinds;
    (void)self;
    TypedData_Get_Struct(root, struct native_node, &nn_type, n);
    names = rb_ary_new();
    addrs = rb_ary_new();
    depths = rb_ary_new();
    kinds = rb_ary_new();
    walk_addresses_impl(n->ptr, 0, names, addrs, depths, kinds);
    return rb_ary_new3(4, names, addrs, depths, kinds);
}

/* ---- Raw child addresses (leptris-ruby#587 shadow lane) ----------
 * The per-node counterpart of walk_addresses: ONE crossing returns
 * the parent's direct children as raw addresses + node kinds — no
 * wrapper mint, no identity-cache writes; kinds are the f_children_ex
 * ints (0 = element). Accepts a NativeNode handle or a raw address
 * Integer. Read-only consumers pair it with the address-keyed read
 * faces; a mutable, identity-backed handle mints through the normal
 * wrap path on first write. */
static VALUE nf_children_addrs(VALUE self, VALUE parent)
{
    void **buf;
    int *kinds;
    void *ptr;
    int count, i;
    VALUE addrs, kind_vals;
    (void)self;
    if (RB_INTEGER_TYPE_P(parent)) {
        ptr = (void *)(uintptr_t)NUM2ULL(parent);
    } else {
        struct native_node *n;
        TypedData_Get_Struct(parent, struct native_node, &nn_type, n);
        ptr = n->ptr;
    }
    count = fetch_children_two_call(ptr, &buf, &kinds);
    addrs = rb_ary_new2(count > 0 ? count : 0);
    kind_vals = rb_ary_new2(count > 0 ? count : 0);
    for (i = 0; i < count; i++) {
        rb_ary_push(addrs, ULL2NUM((uint64_t)(uintptr_t)buf[i]));
        rb_ary_push(kind_vals, INT2NUM(kinds[i]));
    }
    ruby_xfree(buf);
    ruby_xfree(kinds);
    return rb_ary_new3(2, addrs, kind_vals);
}

/* ---- Struct plan executor (moxml "miles faster" round) ------------
 * The consumer's shape compiles to spec: name (interned String) ->
 * [Struct class, attrs Hash (name -> slot Symbol), text slot Symbol
 * or nil, children slot Symbol or nil]. C walks the subtree
 * pre-order, mints typed structs directly (rb_struct_new +
 * rb_struct_aset), and attaches each to the nearest OPEN frame —
 * exactly Moxml::Plan's semantics: an unmatched element is a
 * barrier (its matched descendants surface at top level). Zero
 * Ruby frames and zero intermediate rows per element. */
static void plan_walk(void *node, int depth, VALUE spec, VALUE stack,
                      VALUE roots)
{
    if (f_node_type(node) == WS_NODE_ELEMENT) {
        const char *name_c = f_elem_name(node);
        VALUE entry = name_c ? rb_hash_aref(spec,
                            rb_enc_interned_str(name_c, strlen(name_c),
                                                rb_utf8_encoding()))
                             : Qnil;

        /* Complete deeper frames: pre-order means any open frame at
         * depth >= this element's depth belongs to an earlier
         * subtree that ended before this row. */
        while (RARRAY_LEN(stack) >= 2 &&
               NUM2INT(rb_ary_entry(stack, RARRAY_LEN(stack) - 2)) >=
                 depth) {
            rb_ary_pop(stack);
            rb_ary_pop(stack);
        }

        if (!NIL_P(entry)) {
            /* volatile: keep live VALUEs on the C stack so the
             * conservative scanner sees them on every ABI (windows
             * x64 keeps some only in callee-saved registers). */
            volatile VALUE klass = rb_ary_entry(entry, 0);
            volatile VALUE attrs_spec = rb_ary_entry(entry, 1);
            volatile VALUE text_slot = rb_ary_entry(entry, 2);
            volatile VALUE children_slot = rb_ary_entry(entry, 3);
            volatile VALUE value = rb_class_new_instance(0, NULL, klass);

            for (void *a = f_attr_first(node); a; a = f_attr_next(a)) {
                const char *an = f_attr_name(a);
                VALUE slot = an ? rb_hash_aref(attrs_spec,
                                      rb_enc_interned_str(an, strlen(an),
                                                          rb_utf8_encoding()))
                                : Qnil;
                const char *av = f_attr_value(node, a);
                if (NIL_P(slot)) continue;
                if (RB_TYPE_P(slot, T_ARRAY) && RARRAY_LEN(slot) == 2) {
                    /* Typed entry [slot, tag]: 1 = integer, 2 = float
                     * (strtod — the engine's float getter is 32-bit
                     * and loses 19.99), 3 = boolean. Parsed C-side
                     * from the fetched bytes: no Ruby String is
                     * materialized for typed slots; unparseable
                     * input degrades to the raw String (#1269a
                     * lenient). */
                    VALUE typed_slot = RARRAY_AREF(slot, 0);
                    int tag = FIX2INT(RARRAY_AREF(slot, 1));
                    char *end = NULL;
                    if (av && tag == 1) {
                        long lv = strtol(av, &end, 10);
                        if (end != av) {
                            rb_struct_aset(value, typed_slot, LONG2NUM(lv));
                            continue;
                        }
                    } else if (av && tag == 2) {
                        double dv = strtod(av, &end);
                        if (end != av) {
                            rb_struct_aset(value, typed_slot, DBL2NUM(dv));
                            continue;
                        }
                    } else if (av && tag == 3) {
                        if (av[0] == 't' || av[0] == '1' ||
                            av[0] == 'y' || av[0] == 'Y') {
                            rb_struct_aset(value, typed_slot, Qtrue);
                        } else {
                            rb_struct_aset(value, typed_slot, Qfalse);
                        }
                        continue;
                    }
                    rb_struct_aset(value, typed_slot,
                                   av ? rb_utf8_str_new_cstr(av) : Qnil);
                    continue;
                }
                rb_struct_aset(value, slot,
                               av ? rb_utf8_str_new_cstr(av) : Qnil);
            }
            if (!NIL_P(text_slot)) {
                VALUE t_slot = text_slot;
                int t_tag = 0;
                if (RB_TYPE_P(t_slot, T_ARRAY) && RARRAY_LEN(t_slot) == 2) {
                    t_tag = FIX2INT(RARRAY_AREF(t_slot, 1));
                    t_slot = RARRAY_AREF(t_slot, 0);
                }
                void *c;
                for (c = f_first_child(node); c; c = f_next_sibling(c)) {
                    if (f_node_type(c) == WS_NODE_TEXT) {
                        const char *t = f_text_content(c);
                        if (!t) {
                            rb_struct_aset(value, t_slot, Qnil);
                        } else if (t_tag == 1) {
                            rb_struct_aset(value, t_slot,
                                           LONG2NUM(strtol(t, NULL, 10)));
                        } else if (t_tag == 2) {
                            rb_struct_aset(value, t_slot,
                                           DBL2NUM(strtod(t, NULL)));
                        } else if (t_tag == 3) {
                            rb_struct_aset(value, t_slot,
                                           (t[0] == 't' || t[0] == '1') ? Qtrue : Qfalse);
                        } else {
                            rb_struct_aset(value, t_slot,
                                           rb_utf8_str_new_cstr(t));
                        }
                        break;
                    }
                }
            }

            /* attach: nearest open frame carrying a children array;
             * barriers (unmatched ancestors) and the root surface
             * the value at top level — Moxml::Plan's contract. */
            if (RARRAY_LEN(stack) >= 2 &&
                rb_ary_entry(stack, RARRAY_LEN(stack) - 1) != Qnil) {
                rb_ary_push(rb_ary_entry(stack, RARRAY_LEN(stack) - 1),
                            value);
            } else {
                rb_ary_push(roots, value);
            }
            RB_GC_GUARD(value);
            RB_GC_GUARD(entry);

            if (!NIL_P(children_slot)) {
                VALUE children = rb_ary_new();
                rb_struct_aset(value, children_slot, children);
                rb_ary_push(stack, INT2NUM(depth));
                rb_ary_push(stack, children);
            }
        } else {
            /* unmatched: barrier frame — descendants must not
             * attach through it (Moxml::Plan parity). */
            rb_ary_push(stack, INT2NUM(depth));
            rb_ary_push(stack, Qnil);
        }

        void *c;
        for (c = f_first_child(node); c; c = f_next_sibling(c)) {
            plan_walk(c, depth + 1, spec, stack, roots);
        }
    } else if (f_node_type(node) == WS_NODE_DOCTYPE ||
               f_node_type(node) == 9) {
        void *dc = f_first_child(node);
        while (dc) {
            plan_walk(dc, depth, spec, stack, roots);
            dc = f_next_sibling(dc);
        }
    }
}

/* Capability marker (moxml): the executor understands typed spec
 * entries ([slot, tag] attr/text slots; 1 = integer, 2 = float via
 * strtod, 3 = boolean, lenient raw-String fallback). Consumers
 * probe this instead of version-gating — lockstep releases can
 * publish without the face. */
static VALUE nf_plan_structs_typed_p(VALUE self)
{
    (void)self;
    return Qtrue;
}

/* ---- Bulk attribute rows (leptris-ruby#278) ----------------------
 * One C crossing per element: walks the attribute chain and
 * returns a flat [name, value, address, ...] array. Names
 * interned (they repeat), values fresh UTF-8 strings, addresses
 * as Integers for Attr c_handle reconstruction. Identical data
 * to the per-attribute FFI chain (first/next/get_name/get_value,
 * 4 crossings each) — the win amplifies with attribute density
 * (40-attr elements: ~7x on the listing). */
/* ---- Single-crossing element construction (leptris#1344) --------
 * Creates an element attached under parent (parent_addr 0 = free
 *floating, owner document only) with all attributes set — ONE
 * Ruby->C crossing for the whole construction. Internal calls are
 * C->C dlsym dispatches (create_child = create+attach in one
 * engine call; set_attr per attribute). Returns the new node's
 * address for wrapper minting. */
/* Creation core shared by the raw-address face and the #340
 * wrapper-returning variant: single-crossing arena create +
 * attributes when the engine has #1344, else create + per-pair
 * sets. Returns the raw element pointer (NULL on failure). */
static void *create_elem_core(void *doc_ptr, void *parent,
                              const char *cname, VALUE attrs)
{
    if (f_elem_new_with_attrs && doc_ptr && parent &&
        RARRAY_LEN(attrs) > 0 && RARRAY_LEN(attrs) % 2 == 0) {
        /* Engine single-crossing construction (1.9.236+): arena
         * create + all attributes with no per-attr calls at all. */
        long n = RARRAY_LEN(attrs) / 2;
        const char **names = ALLOCA_N(const char *, n);
        const char **values = ALLOCA_N(const char *, n);
        for (long i = 0; i < n; i++) {
            /* Hoist to lvalues: truffleruby's StringValueCStr takes
             * the address of its argument (RARRAY_AREF is not one). */
            VALUE an = RARRAY_AREF(attrs, 2 * i);
            VALUE av = RARRAY_AREF(attrs, 2 * i + 1);
            names[i] = StringValueCStr(an);
            values[i] = StringValueCStr(av);
        }
        void *elem = f_elem_new_with_attrs(doc_ptr, cname, names,
                                           values, n);
        if (!elem) return NULL;
        /* The face creates a floating element owned by the
         * document — append under the parent afterwards. */
        f_append_child(parent, elem);
        return elem;
    }

    void *elem = parent ? f_create_child(parent, cname) : NULL;
    if (!elem) return NULL;

    long i, n = RARRAY_LEN(attrs);
    for (i = 0; i + 1 < n; i += 2) {
        VALUE an = RARRAY_AREF(attrs, i);
        VALUE av = RARRAY_AREF(attrs, i + 1);
        f_set_attr(elem, StringValueCStr(an), StringValueCStr(av));
    }
    return elem;
}

/* leptris-ruby#539: the ATTACHED construction faces are
 * wrapper-visible mutations — they splice a built child under a
 * parent — so they run the same freed/readonly gates and version
 * bump as every other write face (bump before the call: a failed
 * mutation merely discards memos). The raw-address face keeps the
 * legacy Integer-document contract (moxml's pre-#340 callers pass
 * doc.c_address): a bare engine address cannot reach the Document
 * object, so the gate runs only when the caller names it. */
static VALUE nf_create_element_with_attrs(VALUE self, VALUE document,
                                          VALUE parent_addr, VALUE name,
                                          VALUE attrs)
{
    void *doc_ptr;
    void *parent;
    void *elem;

    parent = NIL_P(parent_addr)
                 ? NULL
                 : (void *)(uintptr_t)NUM2ULL(parent_addr);
    if (!NIL_P(document) && !RB_INTEGER_TYPE_P(document)) {
        if (NIL_P(rb_ivar_get(document, id_iv_c_address)))
            rb_raise(c_use_after_free_error,
                     "owning document has been freed");
        /* The bump rides the ATTACH: a free-floating create mutates
         * no tree (detached-create discipline, no bump). */
        if (parent)
            document_advance_version(document);
        doc_ptr = doc_ptr_of(document);
    } else {
        doc_ptr = NIL_P(document)
                      ? NULL
                      : (void *)(uintptr_t)NUM2ULL(document);
    }
    elem = create_elem_core(doc_ptr, parent,
                            StringValueCStr(name), attrs);
    return elem ? ULL2NUM((uintptr_t)elem) : Qnil;
}

/* #340 construction registration: create + attach + attributes in
 * one crossing AND mint the wrapper C-side — the registered
 * consumer klass when one is installed for elements (TypedData
 * path + native-cache identity), else the binding Element minted
 * exactly like nf_create_binding_element. The caller receives a
 * contract-carrying node straight from the crossing; no separate
 * Node.wrap, no consumer re-wrap. */
static VALUE nf_create_element_with_attrs_wrapped(
    VALUE self, VALUE document, VALUE parent_addr, VALUE name,
    VALUE attrs)
{
    void *doc_ptr;
    void *parent;
    void *elem;
    VALUE ck, key, node, cache;

    (void)self;
    parent = NIL_P(parent_addr)
                 ? NULL
                 : (void *)(uintptr_t)NUM2ULL(parent_addr);
    if (NIL_P(rb_ivar_get(document, id_iv_c_address)))
        rb_raise(c_use_after_free_error,
                 "owning document has been freed");
    /* #539: attached construction bumps the version — the same
     * discipline as append_binding_child (bump before the call; a
     * failed mutation merely discards memos) — so version-stamped
     * memos (C content, walk-reads) retire across the splice.
     * Free-floating creates (parent_addr 0) mutate no tree and
     * stay bump-free, like the detached create faces. */
    if (parent)
        document_advance_version(document);
    doc_ptr = doc_ptr_of(document);
    elem = create_elem_core(doc_ptr, parent,
                            StringValueCStr(name), attrs);
    if (!elem) return Qnil;
    resolve_binding_classes();
    ck = doc_klass_for_kind(document, 0 /* element */);
    if (!NIL_P(ck))
        return mint_consumer_node(ck, document, elem);

    key = ULL2NUM((uint64_t)(uintptr_t)elem);
    cache = binding_cache_of(document);
    node = rb_hash_aref(cache, key);
    if (!NIL_P(node)) return node;
    node = rb_obj_alloc(c_b_element);
    rb_iv_set(node, "@c_address", key);
    rb_iv_set(node, "@document", document);
    rb_iv_set(node, "@parent", Qnil);
    rb_iv_set(node, "@structure_memoizable", Qtrue);
    rb_iv_set(node, "@native_fast", Qtrue);
    rb_iv_set(node, "@pub_document", document);
    rb_iv_set(node, "@addr_reads_fast", Qtrue);
    rb_iv_set(node, "@node_type", INT2FIX(0));
    rb_hash_aset(cache, key, node);
    return node;
}

/* construction item 04 (moxml build row): ONE construction crossing for the
 * consumer build shape — create + attrs + attach + optional text +
 * version bump + consumer mint, all in C off the PARENT WRAPPER's
 * struct (the document comes from the struct: no FFI twin, no
 * bridge, no per-element document climb on the Ruby side). Nokogiri's
 * equivalent shape is five separate crossings (Node.new, []= x2,
 * content=, add_child) + five wrapper allocs; this face is one
 * crossing + one wrapper. attrs arrives FLATTENED (name, value, ...)
 * like create_element_with_attrs_wrapped; text may be nil. */
static VALUE nn_add_element_full(VALUE self, VALUE name, VALUE attrs,
                                 VALUE text)
{
    struct native_node *pn;
    VALUE doc, ck, node;
    void *doc_ptr, *elem;
    int st;

    resolve_binding_classes();
    TypedData_Get_Struct(self, struct native_node, &nn_type, pn);
    doc = pn->document;
    if (NIL_P(doc) || NIL_P(rb_ivar_get(doc, id_iv_c_address)))
        rb_raise(c_use_after_free_error,
                 "owning document has been freed");
    if (rb_ivar_get(doc, id_iv_readonly) == Qtrue)
        rb_raise(c_readonly_error,
                 "document is readonly — mutation attempted");
    /* Bump before the call: a failed construction merely discards
     * memos (the #539 discipline). */
    rb_ivar_set(doc, id_iv_version,
                LONG2FIX(FIX2LONG(rb_ivar_get(doc, id_iv_version)) + 1));
    doc_ptr = doc_ptr_of(doc);
    elem = create_elem_core(doc_ptr, pn->ptr,
                            StringValueCStr(name), attrs);
    if (!elem) return Qnil;
    if (!NIL_P(text)) {
        st = f_elem_set_text(elem, StringValueCStr(text));
        check_status_c(st);
    }
    ck = doc_klass_for_kind(doc, 0 /* element */);
    if (!NIL_P(ck)) {
        node = mint_consumer_node(ck, doc, elem);
        /* The #508 identity contract, born-primed from the parent
         * wrapper: @native is the node itself and the contract state
         * (@context/@adapter) copies off self, so the consumer's
         * per-child wrap prime disappears from the build row. */
        rb_ivar_set(node, id_iv_mx_native, node);
        if (!mx_primed_p(node)) {
            VALUE cx = mx_node_context(self);
            if (!NIL_P(cx)) {
                VALUE ad = mx_node_adapter(self);
                rb_ivar_set(node, id_iv_mx_context, cx);
                if (!NIL_P(ad)) rb_ivar_set(node, id_iv_mx_adapter, ad);
                mx_prime_node(node, cx, ad);
            }
        }
        return node;
    }

    node = rb_hash_aref(native_cache_of(doc),
                        ULL2NUM((uint64_t)(uintptr_t)elem));
    if (!NIL_P(node)) return node;
    node = rb_obj_alloc(c_b_element);
    rb_iv_set(node, "@c_address", ULL2NUM((uint64_t)(uintptr_t)elem));
    rb_iv_set(node, "@document", doc);
    rb_iv_set(node, "@parent", Qnil);
    rb_iv_set(node, "@structure_memoizable", Qtrue);
    rb_iv_set(node, "@native_fast", Qtrue);
    rb_iv_set(node, "@pub_document", doc);
    rb_iv_set(node, "@addr_reads_fast", Qtrue);
    rb_iv_set(node, "@node_type", INT2FIX(0));
    rb_hash_aset(native_cache_of(doc),
                 ULL2NUM((uint64_t)(uintptr_t)elem), node);
    return node;
}

static VALUE nf_attribute_rows(VALUE self, VALUE document, VALUE addr)
{
    (void)self;
    (void)document;
    void *node = (void *)(uintptr_t)NUM2ULL(addr);
    VALUE out = rb_ary_new();
    if (f_node_type(node) != WS_NODE_ELEMENT) return out;

    for (void *a = f_attr_first(node); a; a = f_attr_next(a)) {
        const char *an = f_attr_name(a);
        const char *av = f_attr_value(node, a);
        rb_ary_push(out, an ? rb_enc_interned_str(an, strlen(an),
                                                  rb_utf8_encoding())
                            : Qnil);
        rb_ary_push(out, av ? rb_utf8_str_new_cstr(av) : Qnil);
        rb_ary_push(out, ULL2NUM((uintptr_t)a));
    }
    return out;
}

/* ruby#586 ask 1: the flat packet face — [name1, value1, ...] in one
 * crossing, with no per-attribute Attr/Pointer objects, no slice
 * arrays and no identity-cache writes. Names interned, values fresh.
 * Read-only consumers zip the flat array themselves. */
static VALUE nf_attribute_packet(VALUE self, VALUE document, VALUE addr)
{
    (void)self;
    (void)document;
    void *node = (void *)(uintptr_t)NUM2ULL(addr);
    VALUE out = rb_ary_new();
    if (f_node_type(node) != WS_NODE_ELEMENT) return out;

    for (void *a = f_attr_first(node); a; a = f_attr_next(a)) {
        const char *an = f_attr_name(a);
        const char *av = f_attr_value(node, a);
        rb_ary_push(out, an ? rb_enc_interned_str(an, strlen(an),
                                                  rb_utf8_encoding())
                            : Qnil);
        rb_ary_push(out, av ? rb_utf8_str_new_cstr(av) : Qnil);
    }
    return out;
}

static VALUE nf_plan_structs(VALUE self, VALUE document, VALUE addr,
                             VALUE spec)
{
    (void)self;
    (void)document;
    VALUE roots = rb_ary_new();
    VALUE stack = rb_ary_new();
    plan_walk((void *)(uintptr_t)NUM2ULL(addr), 0, spec, stack, roots);
    RB_GC_GUARD(spec);
    RB_GC_GUARD(stack);
    return roots;
}

/* ---- inner_html in one C pass (TODO.perf/18) --------------------
 * Serializes the receiver's children into one growable buffer:
 * elements via leptris_element_serialize_into (the same opts the
 * Ruby loop passed), text XML-escaped with the binding's entity
 * set (& < > \r), CDATA/comments/PIs wrapped raw — byte-identical
 * to Element#inner_html's per-child loop. */
static void inner_ensure(struct native_scratch *sc, size_t need)
{
    if (need > sc->inner_cap) {
        sc->inner_cap = need < 64 ? 64 : need;
        sc->inner_buf = ruby_xrealloc(sc->inner_buf, sc->inner_cap);
    }
}

static size_t inner_append_raw(struct native_scratch *sc, const char *s,
                               size_t len, size_t at)
{
    inner_ensure(sc, at + len + 1);
    if (len)
        memcpy(sc->inner_buf + at, s, len);
    return at + len;
}

static size_t inner_append_escaped(struct native_scratch *sc, const char *s,
                                   size_t at)
{
    for (; s && *s; s++) {
        const char *repl;
        size_t rl;
        switch (*s) {
        case '&':  repl = "&amp;";  rl = 5; break;
        case '<':  repl = "&lt;";   rl = 4; break;
        case '>':  repl = "&gt;";   rl = 4; break;
        case '\r': repl = "&#xD;"; rl = 5; break;
        default:   repl = NULL;     rl = 0; break;
        }
        if (repl) {
            at = inner_append_raw(sc, repl, rl, at);
        } else {
            inner_ensure(sc, at + 2);
            sc->inner_buf[at++] = *s;
        }
    }
    return at;
}

static VALUE nf_fast_inner_xml(VALUE self, VALUE addr)
{
    void *node = (void *)(uintptr_t)NUM2ULL(addr);
    void *child;
    struct serialize_opts opts;
    struct native_scratch *sc = native_scratch();
    size_t at = 0, needed;

    (void)self;
    opts.indent = 0;
    opts.xml_declaration = 1; /* matches element_xml_default */
    opts.encoding = NULL;
    inner_ensure(sc, 4096);
    for (child = f_first_child(node); child != NULL;
         child = f_next_sibling(child)) {
        switch (f_node_type(child)) {
        case 0: /* element */
            needed = f_elem_serialize(child, sc->inner_buf + at,
                                      sc->inner_cap - at, NULL, &opts);
            if (needed > 0) {
                if (needed > sc->inner_cap - at) {
                    inner_ensure(sc, at + needed);
                    needed = f_elem_serialize(child, sc->inner_buf + at,
                                              sc->inner_cap - at, NULL, &opts);
                }
                at += needed - 1; /* size includes the NUL */
            }
            break;
        case 1: /* text */
            at = inner_append_escaped(sc, f_text_content(child), at);
            break;
        case 2: /* comment */
            at = inner_append_raw(sc, "<!--", 4, at);
            at = inner_append_escaped(sc, f_comment_content(child), at);
            at = inner_append_raw(sc, "-->", 3, at);
            break;
        case 3: { /* CDATA */
            const char *c = f_cdata_content(child);
            at = inner_append_raw(sc, "<![CDATA[", 9, at);
            at = inner_append_raw(sc, c, c ? strlen(c) : 0, at);
            at = inner_append_raw(sc, "]]>", 3, at);
            break;
        }
        case 4: { /* PI — the binding strips leading whitespace from
                   * the data before joining (read_pi_data parity). */
            const char *data = f_pi_data(child);
            while (data && (*data == ' ' || *data == '\t' ||
                            *data == '\r' || *data == '\n'))
                data++;
            at = inner_append_raw(sc, "<?", 2, at);
            at = inner_append_escaped(sc, f_pi_target(child), at);
            if (data && *data) {
                at = inner_append_raw(sc, " ", 1, at);
                at = inner_append_escaped(sc, data, at);
            }
            at = inner_append_raw(sc, "?>", 2, at);
            break;
        }
        default:
            break;
        }
    }
    return rb_utf8_str_new(sc->inner_buf, at);
}

/* ---- Adoption-lift predicate (TODO.perf/09, #204 ask 3) ---------
 * The #178/#208 namespace lift + pruning runs on EVERY attach and
 * costs several FFI round-trips even when provably a no-op. This
 * predicate answers in ONE dispatch: false when the node carries
 * no namespace declarations AND its name has no prefix — the
 * common programmatic-build shape (bare names, no namespaces). */
/* ---- Document lifetime in C (TODO.perf/12) ----------------------
 * A TypedData handle holding the C document pointer, referenced
 * only by the binding Document's @doc_handle ivar — its lifetime
 * IS the document's. dfree releases the C document directly: no
 * Ruby finalizer, no FFI dispatch from finalizer context.
 * Document#free releases the pointer first, so dfree no-ops —
 * the same double-free protocol the Freed struct enforces on the
 * Ruby-finalizer path (which stays for LEPTRIS_NO_NATIVE). */
struct doc_handle {
    void *doc;
};

/* An absorbed source (engine #1548/#1557) goes through the engine too:
 * while its absorber lives the call only drops the handle, and once the
 * absorber died first the engine deferred the real release to this
 * call. Skipping it left the handle count at one, so the absorber always
 * deferred and the source was never released.
 * leptris-ruby#784: an absorbed source that borrowed nothing (no pool
 * node reachable from the absorber's tree) has its absorb link
 * released first, so this free is the REAL release — bounded retention.
 * The engine refuses (state unchanged) while a borrowed node remains. */
static void dh_free(void *p)
{
    struct doc_handle *h = p;
    if (h->doc) {
        if (f_doc_unabsorb) f_doc_unabsorb(h->doc);
        f_doc_free(h->doc);
    }
    h->doc = NULL;
}

static size_t dh_size(const void *p)
{
    (void)p;
    return sizeof(struct doc_handle);
}

static const rb_data_type_t dh_type = {
    "Leptris/XML/DocHandle",
    { 0, dh_free, dh_size, },
    0, 0, RUBY_TYPED_FREE_IMMEDIATELY
};

static VALUE c_doc_handle;
static ID id_iv_doc_handle, id_freed_new, id_alive;

/* Node#dup in one dispatch (TODO.perf/30): engine create +
 * lifetime handle + document wrapper + element_copy + the copy
 * wrapped-and-rooted (memo-seeded). The namespace lift stays a
 * Ruby decision (skip_adoption_lift? — the copy_of seam's
 * semantics, #696/#721/#812). */
static VALUE nf_copy_binding_element(VALUE self, VALUE document,
                                     VALUE addr)
{
    void *doc, *copy;
    VALUE new_doc, doc_addr, handle, freed, root;
    struct doc_handle *h;

    (void)self;
    resolve_binding_classes();
    doc = f_doc_create();
    if (!doc)
        return Qnil;
    doc_addr = ULL2NUM((uint64_t)(uintptr_t)doc);
    new_doc = rb_obj_alloc(c_b_document);
    rb_iv_set(new_doc, "@c_address", doc_addr);
    freed = rb_funcall(c_b_freed, id_freed_new, 1, ID2SYM(id_alive));
    rb_iv_set(new_doc, "@freed", freed);
    rb_iv_set(new_doc, "@readonly", Qfalse);
    rb_iv_set(new_doc, "@version", INT2FIX(0));
    handle = TypedData_Make_Struct(c_doc_handle, struct doc_handle,
                                   &dh_type, h);
    h->doc = doc;
    rb_ivar_set(new_doc, id_iv_doc_handle, handle);

    copy = f_elem_copy((void *)(uintptr_t)NUM2ULL(addr), doc);
    if (!copy) {
        h->doc = NULL; /* the handle releases the empty doc */
        return Qnil;
    }
    root = wrap_addr_node(new_doc, copy);
    rb_ivar_set(new_doc, rb_intern("@root"), root);
    rb_ivar_set(new_doc, rb_intern("@root_version"), INT2FIX(0));
    return new_doc;
}

/* Shared document-wrapper construction from a C document
 * pointer: ivar-seeded wrapper + lifetime handle. Returns the
 * wrapper. (TODO.perf/35 — the create face inlines the same
 * steps.) */
static VALUE build_binding_document(void *doc)
{
    VALUE new_doc, doc_addr, handle, freed;
    struct doc_handle *h;

    doc_addr = ULL2NUM((uint64_t)(uintptr_t)doc);
    new_doc = rb_obj_alloc(c_b_document);
    /* @c_ptr stays nil: the lazy c_ptr accessor mints the
     * FFI::Pointer only when an FFI-seam caller needs it (native
     * faces ride @c_address) — one object less per parsed document.
     * All wrapper ivars use pre-interned IDs (#2604): rb_iv_set
     * interns its name on every call. */
    rb_ivar_set(new_doc, id_iv_c_ptr, Qnil);
    rb_ivar_set(new_doc, id_iv_c_address, doc_addr);
    freed = rb_funcall(c_b_freed, id_freed_new, 1, ID2SYM(id_alive));
    rb_ivar_set(new_doc, id_iv_freed, freed);
    rb_ivar_set(new_doc, id_iv_readonly, Qfalse);
    rb_ivar_set(new_doc, id_iv_version, INT2FIX(0));
    handle = TypedData_Make_Struct(c_doc_handle, struct doc_handle,
                                   &dh_type, h);
    h->doc = doc;
    rb_ivar_set(new_doc, id_iv_doc_handle, handle);
    return new_doc;
}

/* check_status in C (TODO.perf/36): the exact status_message
 * format — "base" or "base (detail)" — so the mutation faces
 * raise instead of returning codes for a Ruby dispatch. */
static void check_status_c(int st)
{
    const char *base, *detail;

    if (st == 0)
        return;
    base = f_status_str(st);
    detail = f_last_err();
    if (detail && *detail)
        rb_raise(c_leptris_error, "%s (%s)",
                 base ? base : "?", detail);
    rb_raise(c_leptris_error, "%s", base ? base : "?");
}

/* Document.parse default path in one dispatch (TODO.perf/35):
 * leptris_parse_string + wrapper + handle. Qnil = parse failure
 * (the caller raises with the same message shape). */
static VALUE nf_parse_binding_document(int argc, VALUE *argv, VALUE self)
{
    void *doc;
    VALUE xml, recover;

    (void)self;
    rb_scan_args(argc, argv, "11", &xml, &recover);
    resolve_binding_classes();
    xml = StringValue(xml);
    if (RTEST(recover) && f_parse_str_ex) {
        /* Recover lane (ruby#465): a best-effort tree plus the
         * engine's parse diagnostics — never NULL for malformed
         * input, so the caller answers a document, not a raise. */
        struct leptris_parse_opts_mirror opts;
        memset(&opts, 0, sizeof(opts));
        opts.recover = 1;
        doc = f_parse_str_ex(RSTRING_PTR(xml),
                             (size_t)RSTRING_LEN(xml), &opts, NULL);
    } else {
        doc = f_parse_str(RSTRING_PTR(xml),
                          (size_t)RSTRING_LEN(xml), NULL);
    }
    return doc ? build_binding_document(doc) : Qnil;
}

/* Fragment lane (TODO.perf/34): parse the markup against the
 * document; returns the fragment's ADDRESS, or Qfalse when the
 * parse fails (status is not surfaced — the caller re-runs the
 * FFI path for the exact error). */
static VALUE nf_parse_fragment_addr(VALUE self, VALUE document,
                                    VALUE xml)
{
    void *frag;
    int status;

    (void)self;
    resolve_binding_classes();
    frag = f_parse_frag(RSTRING_PTR(StringValue(xml)),
                        (size_t)RSTRING_LEN(StringValue(xml)),
                        doc_ptr_of(document), &status);
    return frag ? ULL2NUM((uint64_t)(uintptr_t)frag) : Qfalse;
}

/* One-shot markup append (TODO.perf/34): parse the markup, walk
 * the fragment's children, append each to the parent — one
 * readonly gate + version bump for the whole batch. Returns the
 * appended count; -1 = parse failure; status codes surface as
 * negatives (-1000 - st) for the caller's check_status path. */
static VALUE nf_append_markup(VALUE self, VALUE document,
                              VALUE parent_addr, VALUE xml)
{
    void *frag, *parent, *child, *next_child;
    int status, count = 0;

    (void)self;
    resolve_binding_classes();
    if (NIL_P(rb_ivar_get(document, id_iv_c_address)))
        rb_raise(c_use_after_free_error,
                 "owning document has been freed");
    if (rb_ivar_get(document, id_iv_readonly) == Qtrue)
        rb_raise(c_readonly_error,
                 "document is readonly — mutation attempted");
    frag = f_parse_frag(RSTRING_PTR(StringValue(xml)),
                        (size_t)RSTRING_LEN(StringValue(xml)),
                        doc_ptr_of(document), &status);
    if (!frag)
        return INT2FIX(-1);
    parent = (void *)(uintptr_t)NUM2ULL(parent_addr);
    rb_ivar_set(document, id_iv_version,
                LONG2FIX(FIX2LONG(rb_ivar_get(document, id_iv_version)) + 1));
    /* Appending DETACHES the child from the fragment — capture
     * the next sibling before each move or the walk corrupts. */
    for (child = f_first_child(frag); child != NULL; child = next_child) {
        next_child = f_next_sibling(child);
        status = f_append_child(parent, child);
        if (status != 0)
            check_status_c(status);
        count++;
    }
    return INT2FIX(count);
}

static VALUE nf_doc_handle_attach(VALUE self, VALUE document)
{
    struct doc_handle *h;
    VALUE handle;

    (void)self;
    handle = TypedData_Make_Struct(c_doc_handle, struct doc_handle,
                                   &dh_type, h);
    h->doc = doc_ptr_of(document);
    rb_ivar_set(document, id_iv_doc_handle, handle);
    return handle;
}

/* Document#free already released the C memory through the FFI
 * seam; detach so the GC-pass dfree no-ops. */
static VALUE nf_doc_handle_release(VALUE self, VALUE document)
{
    VALUE handle = rb_ivar_get(document, id_iv_doc_handle);
    (void)self;
    if (handle != Qnil) {
        struct doc_handle *h;
        TypedData_Get_Struct(handle, struct doc_handle, &dh_type, h);
        h->doc = NULL;
    }
    return Qnil;
}

/* ---- Native faces for the remaining default-path FFI crossings
 * (#787) ---------------------------------------------------------
 * The binding's default lane reads nodes, XPath results, document
 * state and namespace declarations through these address-based
 * dispatch faces; the portable FFI surface stays the fallback for
 * installs without the compiled bundle (ruby-platform gem without
 * a compiler, LEPTRIS_NO_NATIVE=1). The Ruby seam calls them only
 * when the native layer is loaded, so no NameError can reach a
 * degraded install (#799). */
static VALUE nf_last_error(VALUE self)
{
    const char *s;
    (void)self;
    s = f_last_err();
    return s ? rb_utf8_str_new_cstr(s) : Qnil;
}

static VALUE nf_node_type(VALUE self, VALUE addr)
{
    (void)self;
    return INT2FIX(f_node_type((void *)(uintptr_t)NUM2ULL(addr)));
}

/* Node navigation returns binding wrappers through wrap_addr_node
 * so the identity cache, class dispatch and the @addr_reads_fast /
 * @native_fast flags match the walk faces. */
static VALUE nf_node_parent(VALUE self, VALUE document, VALUE addr)
{
    void *p;
    (void)self;
    resolve_binding_classes();
    p = f_parent((void *)(uintptr_t)NUM2ULL(addr));
    return p ? wrap_addr_node(document, p) : Qnil;
}

static VALUE nf_node_next_sibling(VALUE self, VALUE document, VALUE addr)
{
    void *p;
    (void)self;
    resolve_binding_classes();
    p = f_next_sibling((void *)(uintptr_t)NUM2ULL(addr));
    return p ? wrap_addr_node(document, p) : Qnil;
}

static VALUE nf_node_previous_sibling(VALUE self, VALUE document, VALUE addr)
{
    void *p;
    (void)self;
    resolve_binding_classes();
    p = f_prev_sibling((void *)(uintptr_t)NUM2ULL(addr));
    return p ? wrap_addr_node(document, p) : Qnil;
}

static VALUE nf_node_first_child(VALUE self, VALUE document, VALUE addr)
{
    void *p;
    (void)self;
    resolve_binding_classes();
    p = f_first_child((void *)(uintptr_t)NUM2ULL(addr));
    return p ? wrap_addr_node(document, p) : Qnil;
}

static VALUE nf_document_root(VALUE self, VALUE document)
{
    void *p;
    (void)self;
    resolve_binding_classes();
    p = f_doc_root(doc_ptr_of(document));
    return p ? wrap_addr_node(document, p) : Qnil;
}

static VALUE nf_freeze_binding_document(VALUE self, VALUE document)
{
    (void)self;
    f_doc_freeze(doc_ptr_of(document));
    return Qnil;
}

/* Explicit Document#free in one dispatch: unabsorb (when the
 * engine carries the face), release, detach the TypedData handle so
 * the GC-pass dfree no-ops. A nil @c_address (never materialized
 * or already released) is a no-op. */
static VALUE nf_free_binding_document(VALUE self, VALUE document)
{
    VALUE addr, handle;
    void *doc;
    (void)self;
    addr = rb_ivar_get(document, id_iv_c_address);
    doc = NIL_P(addr) ? NULL : (void *)(uintptr_t)NUM2ULL(addr);
    if (doc) {
        if (f_doc_unabsorb) f_doc_unabsorb(doc);
        f_doc_free(doc);
    }
    handle = rb_ivar_get(document, id_iv_doc_handle);
    if (handle != Qnil) {
        struct doc_handle *h;
        TypedData_Get_Struct(handle, struct doc_handle, &dh_type, h);
        h->doc = NULL;
    }
    return Qnil;
}

static VALUE nf_result_type(VALUE self, VALUE addr)
{
    (void)self;
    return INT2FIX(f_xp_type((void *)(uintptr_t)NUM2ULL(addr)));
}

static VALUE nf_result_count(VALUE self, VALUE addr)
{
    (void)self;
    return SIZET2NUM(f_xp_count((void *)(uintptr_t)NUM2ULL(addr)));
}

static VALUE nf_result_boolean(VALUE self, VALUE addr)
{
    (void)self;
    return f_xp_bool((void *)(uintptr_t)NUM2ULL(addr)) ? Qtrue : Qfalse;
}

static VALUE nf_result_number(VALUE self, VALUE addr)
{
    (void)self;
    return DBL2NUM(f_xp_num((void *)(uintptr_t)NUM2ULL(addr)));
}

/* Owned char* scalar: copied under the GC-safe constructor, then
 * released through leptris_free_string (the FFI seam's contract). */
static VALUE nf_result_string(VALUE self, VALUE addr)
{
    char *s;
    VALUE out;
    (void)self;
    s = f_xp_str((void *)(uintptr_t)NUM2ULL(addr));
    if (!s) return Qnil;
    out = rb_utf8_str_new_cstr(s);
    f_free_str(s);
    return out;
}

static VALUE nf_result_free(VALUE self, VALUE addr)
{
    void *r = (void *)(uintptr_t)NUM2ULL(addr);
    (void)self;
    if (r) f_xp_free(r);
    return Qnil;
}

/* Indexed result entry -> binding wrapper: identity-cached exactly
 * like Node.wrap, with the synthetic attribute/text value capture
 * (owner anchor included). A deferred "other" kind routes through
 * wrap_addr_node so the class dispatch matches Node.wrap. Qnil for
 * a compacted/NULL slot. */
static VALUE nf_result_at(VALUE self, VALUE document, VALUE result_val,
                          VALUE index_val)
{
    void *result = (void *)(uintptr_t)NUM2ULL(result_val);
    size_t idx = (size_t)NUM2ULL(index_val);
    void *ptr;
    int kind;
    VALUE cache, key, cached, node;

    (void)self;
    resolve_binding_classes();
    ptr = f_xp_node_get(result, idx);
    if (!ptr) return Qnil;
    cache = binding_cache_of(document);
    key = ULL2NUM((uint64_t)(uintptr_t)ptr);
    cached = rb_hash_aref(cache, key);
    if (!NIL_P(cached) && rb_obj_is_kind_of(cached, c_b_node))
        return cached;
    kind = f_xp_node_kind(result, (int)idx);
    node = materialize_xp_entry(document, cache, result, ptr, kind,
                                (int)idx);
    if (node == m_native_sentinel)
        return wrap_addr_node(document, ptr);
    if (kind != 0 && !NIL_P(node))
        rb_hash_aset(cache, key, node);
    return node;
}

static VALUE nf_fast_namespace(VALUE self, VALUE addr)
{
    const char *s;
    (void)self;
    s = f_elem_ns((void *)(uintptr_t)NUM2ULL(addr));
    return s ? rb_utf8_str_new_cstr(s) : Qnil;
}

/* Own namespace declarations as flat [prefix, uri, ...] pairs —
 * one crossing per element for Element#namespace_definitions. */
static VALUE nf_fast_namespace_definitions(VALUE self, VALUE addr)
{
    void *node = (void *)(uintptr_t)NUM2ULL(addr);
    size_t n, i;
    VALUE out;
    (void)self;
    n = f_elem_ns_count(node);
    out = rb_ary_new_capa((long)(2 * n));
    for (i = 0; i < n; i++) {
        const char *prefix = f_ns_decl_prefix(node, i);
        const char *uri = f_ns_decl_uri(node, i);
        rb_ary_push(out, prefix ? rb_utf8_str_new_cstr(prefix) : Qnil);
        rb_ary_push(out, uri ? rb_utf8_str_new_cstr(uri) : Qnil);
    }
    return out;
}

/* Extended serialization option mirrors (types.h
 * LeptrisSerializeExtOptions — fields appended in order, sized
 * through sizeof so an older engine reads only what it knows). The
 * layout is pinned by the parity specs against SerializeExtStruct. */
struct serialize_ext_opts_mirror {
    int indent_text;
    const char *indent_unit;
    int expand_empty;
    int html_method;
    int indent_html;
};

static VALUE take_owned_xml(char *xml)
{
    struct document_xml_result result;
    if (!xml)
        return rb_utf8_str_new_cstr("");
    result.xml = xml;
    return rb_ensure(document_xml_string, (VALUE)(uintptr_t)&result,
                     document_xml_free, (VALUE)(uintptr_t)&result);
}

static VALUE nf_fast_document_xml_ext(VALUE self, VALUE addr, VALUE indent,
                                      VALUE decl, VALUE encoding,
                                      VALUE indent_text, VALUE indent_unit,
                                      VALUE expand_empty, VALUE html_method,
                                      VALUE indent_html)
{
    struct serialize_opts opts;
    struct serialize_ext_opts_mirror ext;
    (void)self;
    opts.indent = NUM2INT(indent);
    opts.xml_declaration = RTEST(decl) ? 1 : 0;
    opts.encoding = NIL_P(encoding) ? NULL : StringValueCStr(encoding);
    ext.indent_text = RTEST(indent_text) ? 1 : 0;
    ext.indent_unit = NIL_P(indent_unit)
                          ? NULL : StringValueCStr(indent_unit);
    ext.expand_empty = RTEST(expand_empty) ? 1 : 0;
    ext.html_method = NUM2INT(html_method);
    ext.indent_html = RTEST(indent_html) ? 1 : 0;
    return take_owned_xml(
        f_doc_serialize_xml((void *)(uintptr_t)NUM2ULL(addr),
                            &opts, &ext, sizeof(ext)));
}

static VALUE nf_fast_element_xml_ext(VALUE self, VALUE addr, VALUE indent,
                                     VALUE decl, VALUE encoding,
                                     VALUE indent_text, VALUE indent_unit,
                                     VALUE expand_empty, VALUE html_method,
                                     VALUE indent_html)
{
    struct serialize_opts opts;
    struct serialize_ext_opts_mirror ext;
    (void)self;
    opts.indent = NUM2INT(indent);
    opts.xml_declaration = RTEST(decl) ? 1 : 0;
    opts.encoding = NIL_P(encoding) ? NULL : StringValueCStr(encoding);
    ext.indent_text = RTEST(indent_text) ? 1 : 0;
    ext.indent_unit = NIL_P(indent_unit)
                          ? NULL : StringValueCStr(indent_unit);
    ext.expand_empty = RTEST(expand_empty) ? 1 : 0;
    ext.html_method = NUM2INT(html_method);
    ext.indent_html = RTEST(indent_html) ? 1 : 0;
    return take_owned_xml(
        f_elem_serialize_ext_sized((void *)(uintptr_t)NUM2ULL(addr),
                                   &opts, &ext, sizeof(ext)));
}

/* Element HTML (options NULL; html_method=1) — the unsized entry
 * the FFI face used, with the full mirror struct in place. */
static VALUE nf_fast_element_html(VALUE self, VALUE addr)
{
    struct serialize_ext_opts_mirror ext = {0, NULL, 0, 1, 0};
    (void)self;
    return take_owned_xml(
        f_elem_serialize_ext((void *)(uintptr_t)NUM2ULL(addr),
                             NULL, &ext));
}

/* Document HTML with default options: the native HTML mode entry. */
static VALUE nf_fast_document_html(VALUE self, VALUE addr)
{
    (void)self;
    return take_owned_xml(
        f_doc_serialize_html((void *)(uintptr_t)NUM2ULL(addr), NULL));
}

/* The full Document.create in one dispatch: engine create,
 * binding wrapper (ivar-seeded, bypassing initialize), and the
 * lifetime handle. Returns Qnil when the engine refuses. */
static VALUE nf_create_binding_document(VALUE self)
{
    void *doc;
    VALUE document, addr, handle, freed;
    struct doc_handle *h;

    (void)self;
    resolve_binding_classes();
    doc = f_doc_create();
    if (!doc)
        return Qnil;
    addr = ULL2NUM((uint64_t)(uintptr_t)doc);
    document = rb_obj_alloc(c_b_document);
    /* Same shape as build_binding_document (#2604): @c_ptr lazy,
     * pre-interned ivar IDs. */
    rb_ivar_set(document, id_iv_c_ptr, Qnil);
    rb_ivar_set(document, id_iv_c_address, addr);
    freed = rb_funcall(c_b_freed, id_freed_new, 1, ID2SYM(id_alive));
    rb_ivar_set(document, id_iv_freed, freed);
    rb_ivar_set(document, id_iv_readonly, Qfalse);
    rb_ivar_set(document, id_iv_version, INT2FIX(0));
    handle = TypedData_Make_Struct(c_doc_handle, struct doc_handle,
                                   &dh_type, h);
    h->doc = doc;
    rb_ivar_set(document, id_iv_doc_handle, handle);
    return document;
}

/* ---- Batch construction (leptris#2609) --------------------------------
 * Native.build_subtree(document, parent_addr, rows) and
 * Native.build_document(rows) marshal a flat Ruby row array into the
 * engine's packed row blob (leptris/dom/build.h) and materialize the
 * whole subtree / tree in ONE crossing. A row is
 *   [kind, depth, name, text, attrs]
 *   kind   0..4 or :element / :text / :cdata / :comment / :pi
 *   depth  0 = direct child of parent_addr (the document level for
 *          build_document: the root row and prolog/epilog comment/PI)
 *   name   String or nil — element QName / PI target
 *   text   String or nil — text/cdata/comment content, PI data
 *   attrs  Array of [name, value] pairs, or nil — ELEMENT rows only
 * Strings are copied by the engine during the call; the validation is
 * atomic (an invalid table raises and leaves the tree untouched).
 * The packed marshaling raises on a non-String span / wrong arity; the
 * engine reports row validation failures through check_status_c. */

struct rb_blob {
    char *p;
    size_t len;
    size_t cap;
};

static int rb_blob_grow(struct rb_blob *b, size_t extra) {
    if (b->cap >= b->len && b->cap - b->len >= extra) return 1;
    size_t ncap = b->cap ? b->cap : 1024;
    while (ncap - b->len < extra) {
        if (ncap > SIZE_MAX / 2) return 0;
        ncap *= 2;
    }
    char *np = (char *)realloc(b->p, ncap);
    if (!np) return 0;
    b->p = np;
    b->cap = ncap;
    return 1;
}

static void rb_blob_u32(struct rb_blob *b, uint32_t v) {
    if (!rb_blob_grow(b, 4)) rb_raise(c_runtime_error, "out of memory marshaling build rows");
    memcpy(b->p + b->len, &v, 4);
    b->len += 4;
}

static void rb_blob_bytes(struct rb_blob *b, const char *s, size_t n) {
    if (n == 0) return;
    if (!rb_blob_grow(b, n)) rb_raise(c_runtime_error, "out of memory marshaling build rows");
    memcpy(b->p + b->len, s, n);
    b->len += n;
}

static void rb_blob_str_nul(struct rb_blob *b, const char *s, size_t n) {
    rb_blob_bytes(b, s, n);
    if (n) {
        if (!rb_blob_grow(b, 1)) rb_raise(c_runtime_error, "out of memory marshaling build rows");
        b->p[b->len++] = '\0';
    }
}

static uint32_t rb_build_kind(VALUE k) {
    if (FIXNUM_P(k)) {
        long v = FIX2LONG(k);
        if (v < 0 || v > 4)
            rb_raise(c_arg_error, "row kind must be 0..4 or :element/:text/:cdata/:comment/:pi");
        return (uint32_t)v;
    }
    if (SYMBOL_P(k)) {
        ID id = SYM2ID(k);
        if (id == rb_intern("element")) return 0;
        if (id == rb_intern("text")) return 1;
        if (id == rb_intern("cdata")) return 2;
        if (id == rb_intern("comment")) return 3;
        if (id == rb_intern("pi")) return 4;
        rb_raise(c_arg_error, "row kind symbol must be :element/:text/:cdata/:comment/:pi");
    }
    rb_raise(c_type_error, "row kind must be an Integer (0..4) or Symbol");
    return 0;
}

/* String-or-nil span (no Ruby conversion: plain Strings keep their
 * pointer valid while the row array is on the stack). */
static void rb_build_str(VALUE v, const char **s, size_t *n, const char *what) {
    if (NIL_P(v)) {
        *s = NULL;
        *n = 0;
        return;
    }
    if (!RB_TYPE_P(v, T_STRING))
        rb_raise(c_type_error, "%s must be a String or nil", what);
    long len = RSTRING_LEN(v);
    if (len < 0 || (unsigned long)len > 0xFFFFFFFFUL)
        rb_raise(c_arg_error, "%s is too long (4 GiB cap)", what);
    *s = RSTRING_PTR(v);
    *n = (size_t)len;
}

static void rb_build_marshal(struct rb_blob *b, VALUE rows) {
    if (!RB_TYPE_P(rows, T_ARRAY))
        rb_raise(c_type_error, "rows must be an Array of row Arrays");
    long nrows = RARRAY_LEN(rows);
    for (long i = 0; i < nrows; i++) {
        VALUE row = rb_ary_entry(rows, i);
        if (!RB_TYPE_P(row, T_ARRAY))
            rb_raise(c_type_error, "row %ld must be an Array [kind, depth, name, text, attrs]", i);
        long rlen = RARRAY_LEN(row);
        if (rlen < 4 || rlen > 5)
            rb_raise(c_arg_error, "row %ld must be [kind, depth, name, text, attrs]", i);
        uint32_t kind = rb_build_kind(rb_ary_entry(row, 0));
        VALUE dv = rb_ary_entry(row, 1);
        if (!RB_INTEGER_TYPE_P(dv))
            rb_raise(c_type_error, "row %ld depth must be an Integer", i);
        unsigned long depth = NUM2ULONG(dv);
        if (depth > 0xFFFFFFFFUL)
            rb_raise(c_arg_error, "row %ld depth out of range", i);
        const char *name, *text;
        size_t name_len, text_len;
        rb_build_str(rb_ary_entry(row, 2), &name, &name_len, "row name");
        rb_build_str(rb_ary_entry(row, 3), &text, &text_len, "row text");
        VALUE attrs = rlen > 4 ? rb_ary_entry(row, 4) : Qnil;
        long nattr = 0;
        if (!NIL_P(attrs)) {
            if (!RB_TYPE_P(attrs, T_ARRAY))
                rb_raise(c_type_error, "row %ld attrs must be an Array of [name, value] pairs or nil", i);
            nattr = RARRAY_LEN(attrs);
            if ((unsigned long)nattr > 0xFFFFFFFFUL)
                rb_raise(c_arg_error, "row %ld attr count out of range", i);
        }
        rb_blob_u32(b, kind);
        rb_blob_u32(b, (uint32_t)depth);
        rb_blob_u32(b, (uint32_t)nattr);
        rb_blob_u32(b, (uint32_t)name_len);
        rb_blob_u32(b, (uint32_t)text_len);
        rb_blob_u32(b, 0);
        rb_blob_str_nul(b, name, name_len);
        rb_blob_bytes(b, text, text_len);
        for (long a = 0; a < nattr; a++) {
            VALUE pair = rb_ary_entry(attrs, a);
            if (!RB_TYPE_P(pair, T_ARRAY) || RARRAY_LEN(pair) != 2)
                rb_raise(c_arg_error, "row %ld attr %ld must be a [name, value] pair", i, a);
            const char *an, *av;
            size_t anl, avl;
            rb_build_str(rb_ary_entry(pair, 0), &an, &anl, "attr name");
            rb_build_str(rb_ary_entry(pair, 1), &av, &avl, "attr value");
            rb_blob_u32(b, (uint32_t)anl);
            rb_blob_u32(b, (uint32_t)avl);
            rb_blob_str_nul(b, an, anl);
            rb_blob_bytes(b, av, avl);
        }
    }
}

struct rb_build_call {
    struct rb_blob blob;
    VALUE rows;
    void *parent;
    void *out;
    int status;
    int doc_mode;
};

static VALUE rb_build_call_run(VALUE arg) {
    struct rb_build_call *c = (struct rb_build_call *)arg;
    rb_build_marshal(&c->blob, c->rows);
    const void *blob = c->blob.len ? (const void *)c->blob.p : NULL;
    if (c->doc_mode) {
        if (!f_document_build_packed)
            rb_raise(c_runtime_error,
                     "engine lacks the batch build API (leptris_document_build_packed)");
        c->out = f_document_build_packed(blob, c->blob.len, NULL, &c->status);
    } else {
        if (!f_build_subtree_packed)
            rb_raise(c_runtime_error,
                     "engine lacks the batch build API (leptris_build_subtree_packed)");
        c->out = f_build_subtree_packed(c->parent, blob, c->blob.len, NULL,
                                        &c->status);
    }
    return Qnil;
}

static VALUE rb_build_call_cleanup(VALUE arg) {
    struct rb_build_call *c = (struct rb_build_call *)arg;
    free(c->blob.p);
    c->blob.p = NULL;
    c->blob.cap = 0;
    c->blob.len = 0;
    return Qnil;
}

/* Native.build_subtree(document, parent_addr, rows) -> root wrapper.
 * The document is the binding Document (the @c_address/@version/
 * @readonly/@native_cache owner the other binding faces take);
 * parent_addr is the parent element's plain-Integer address. One
 * document version bump covers the whole batch; the returned root is
 * minted in the document's native cache (registered consumer klass
 * when one is registered, NativeNode otherwise) and descendants mint
 * lazily on read through the existing walk faces. */
static VALUE nf_build_subtree(VALUE self, VALUE document, VALUE parent_addr,
                              VALUE rows) {
    struct rb_build_call c;
    (void)self;
    resolve_binding_classes();
    if (NIL_P(rb_ivar_get(document, id_iv_c_address)))
        rb_raise(c_use_after_free_error, "owning document has been freed");
    if (rb_ivar_get(document, id_iv_readonly) == Qtrue)
        rb_raise(c_readonly_error, "document is readonly — mutation attempted");
    memset(&c, 0, sizeof c);
    c.rows = rows;
    c.doc_mode = 0;
    c.parent = (void *)(uintptr_t)NUM2ULL(parent_addr);
    if (!c.parent) rb_raise(c_arg_error, "parent address must be non-zero");
    rb_ensure(rb_build_call_run, (VALUE)&c, rb_build_call_cleanup, (VALUE)&c);
    if (c.status != 0) check_status_c(c.status);
    if (!c.out) rb_raise(c_runtime_error, "leptris_build_subtree_packed failed");
    document_advance_version(document);
    {
        VALUE mk = doc_klass_for_kind(document, 0);
        if (!NIL_P(mk)) return mint_consumer_node(mk, document, c.out);
        return wrap_new(document, c.out);
    }
}

/* Native.build_document(rows) -> new binding Document (the same
 * wrapper create_binding_document builds, with @root pre-seeded to
 * the wrapping element). */
static VALUE nf_build_document(VALUE self, VALUE rows) {
    struct rb_build_call c;
    VALUE document;
    void *root;
    (void)self;
    resolve_binding_classes();
    memset(&c, 0, sizeof c);
    c.rows = rows;
    c.doc_mode = 1;
    rb_ensure(rb_build_call_run, (VALUE)&c, rb_build_call_cleanup, (VALUE)&c);
    if (c.status != 0) check_status_c(c.status);
    if (!c.out) rb_raise(c_runtime_error, "leptris_document_build_packed failed");
    document = build_binding_document(c.out);
    root = f_doc_root(c.out);
    if (root) {
        rb_ivar_set(document, rb_intern("@root"), wrap_addr_node(document, root));
        rb_ivar_set(document, rb_intern("@root_version"), INT2FIX(0));
    }
    return document;
}

/* ---- Address-based fast readers (TODO.perf/01) -----------------
 * The DEFAULT binding classes call these when the bundle is
 * loaded: one C-API dispatch + rb_utf8_str_new_cstr — no FFI
 * marshaling. Addresses come from FFI::Pointer#address (a Ruby
 * ivar read on the ffi gem's Pointer). */
static VALUE nf_name(VALUE self, VALUE addr)
{
    const char *s;
    (void)self;
    s = f_elem_name((void *)(uintptr_t)NUM2ULL(addr));
    return s ? rb_utf8_str_new_cstr(s) : Qnil;
}

/* moxml#460/#1855 ask 2: engine-side name comparison — no String
 * materialization for name-comparing consumers. Qtrue/Qfalse;
 * Qnil when the address is not an element (mirrors nf_name). */
static VALUE nf_name_equals(VALUE self, VALUE addr, VALUE name)
{
    const char *s;
    (void)self;
    s = f_elem_name((void *)(uintptr_t)NUM2ULL(addr));
    if (!s) return Qnil;
    return strcmp(s, StringValueCStr(name)) == 0 ? Qtrue : Qfalse;
}

static VALUE nf_element_text(VALUE self, VALUE addr)
{
    const char *s;
    (void)self;
    s = f_element_text((void *)(uintptr_t)NUM2ULL(addr));
    return s ? rb_utf8_str_new_cstr(s) : Qnil;
}

static VALUE nf_attribute(VALUE self, VALUE addr, VALUE name)
{
    const char *s;
    void *node = (void *)(uintptr_t)NUM2ULL(addr);

    (void)self;
    /* leptris#1712: same non-element guard as nn_attributes. */
    if (f_node_type(node) != WS_NODE_ELEMENT)
        return Qnil;
    s = f_attr(node, StringValueCStr(name));
    return s ? rb_utf8_str_new_cstr(s) : Qnil;
}

static VALUE nf_prefix(VALUE self, VALUE addr)
{
    const char *s;
    (void)self;
    s = f_elem_prefix((void *)(uintptr_t)NUM2ULL(addr));
    return (s && *s) ? rb_utf8_str_new_cstr(s) : Qnil;
}

static VALUE nn_from(VALUE klass, VALUE document, VALUE element)
{
    /* Element address comes through the binding's #c_ptr address;
     * registered in the shared identity cache so parent/sibling
     * round-trips return the same object. */
    struct native_node *n;
    VALUE node = nn_allocate(klass);
    void *ptr = (void *)(uintptr_t)NUM2ULL(
        rb_funcall(element, id_address, 0));
    TypedData_Get_Struct(node, struct native_node, &nn_type, n);
    n->ptr = ptr;
    n->document = document;
    rb_hash_aset(native_cache_of(document),
                 ULL2NUM((uint64_t)(uintptr_t)ptr), node);
    return node;
}

/* Ruby-side bootstrap: resolve the libleptris symbols once, from
 * the path the FFI layer loaded. */
static VALUE leptris_native_resolve_rb(VALUE self, VALUE lib_path)
{
    (void)self;
    resolve_symbols(StringValueCStr(lib_path));
    return Qnil;
}

/*
 * Windows export discipline: a PE DLL exports only what a .def file or
 * __declspec(dllexport) names. native_layer requires the MINOR-SUFFIXED
 * symbol (leptris_native_3_4.so -> Init_leptris_native_3_4), but mkmf
 * generates its own .def listing just the target entry, and depending
 * on toolchain that def can win over ours (aarch64-ucrt ld does not
 * auto-export the rest, so the lookup 127s and the platform silently
 * degrades to the FFI surface). dllexport pins every entry point into
 * the export table on every Windows toolchain; it is a no-op
 * elsewhere.
 */
#if defined(_WIN32)
#  define LEPTRIS_INIT_EXPORT __declspec(dllexport)
#elif defined(__GNUC__) || defined(__clang__)
/* -fvisibility=hidden (extconf) keeps every internal symbol off
 * the dynamic table; the entry points opt back in (#582) so no
 * internal name can clash with another gem's exports. */
#  define LEPTRIS_INIT_EXPORT __attribute__((visibility("default")))
#else
#  define LEPTRIS_INIT_EXPORT
#endif

/* ==== SAX single transport: C callbacks dispatch to Ruby via
 * rb_funcall (~100ns/event). Replaces BOTH Ruby-side transports —
 * the FFI::Function trampolines (~1.3us/event) and the record-
 * then-drain bulk pass — with one path that is fastest for every
 * handler shape. Only the kinds the handler overrides are attached
 * (the engine skips NULL callbacks), preserving the pay-for-what-
 * you-consume property. */

enum sax_kind_bits {
    SK_START_DOC = 1u << 0,
    SK_END_DOC = 1u << 1,
    SK_START_1ARG = 1u << 2,   /* start_element(name) */
    SK_START_2ARG = 1u << 3,   /* start_element(name, attrs) */
    SK_END_ELEM = 1u << 4,
    SK_CHARS = 1u << 5,
    SK_COMMENT = 1u << 6,
    SK_CDATA = 1u << 7,
    SK_PI = 1u << 8,
    SK_START_PREFIX = 1u << 9,
    SK_END_PREFIX = 1u << 10,
    SK_ERROR = 1u << 11
};

static ID id_sax_start_document, id_sax_end_document, id_sax_start_element,
    id_sax_end_element, id_sax_characters, id_sax_comment, id_sax_cdata,
    id_sax_pi, id_sax_start_prefix, id_sax_end_prefix, id_sax_error;

/* #2604: shared frozen empty attrs array for attribute-less start
 * events (the overwhelmingly common shape). Created once at setup;
 * a frozen empty Array is Ractor-shareable, so the static is safe to
 * read from any Ractor. Handlers that mutate the attrs argument (the
 * pre-#2604 contract passed a fresh array) now see a FrozenError —
 * the SAX handler contract is read-only. */
static VALUE sax_empty_attrs;

struct sax_ctx {
    VALUE handler;
    unsigned kinds;
    /* LIFO stack of the start_element name Strings (Ruby Array, so the
     * GC keeps them alive and the C stack scan marks the array
     * itself): end_element hands back the same String object instead
     * of minting a second copy of the tag name. The content is
     * re-checked against the engine's name before reuse, so a handler
     * that mutated the String in place still gets the true name at
     * close. */
    VALUE names;
};

static VALUE sax_utf8_str(const char* s)
{
    return s ? rb_utf8_str_new_cstr(s) : Qnil;
}

/* PI data strips leading whitespace — read_pi_data parity. */
static VALUE sax_pi_data_str(const char* s)
{
    if (!s) return Qnil;
    while (*s == ' ' || *s == '\t' || *s == '\r' || *s == '\n')
        s++;
    return rb_utf8_str_new_cstr(s);
}

static void sax_cb_start_document(void* ud)
{
    struct sax_ctx* c = ud;
    rb_funcall(c->handler, id_sax_start_document, 0);
}

static void sax_cb_end_document(void* ud)
{
    struct sax_ctx* c = ud;
    rb_funcall(c->handler, id_sax_end_document, 0);
}

static void sax_cb_start_element(void* ud, const char* name,
                                 const char** attrs)
{
    struct sax_ctx* c = ud;
    VALUE n = rb_utf8_str_new_cstr(name);
    rb_ary_push(c->names, n);
    if (c->kinds & SK_START_1ARG) {
        rb_funcall(c->handler, id_sax_start_element, 1, n);
        return;
    }
    VALUE pairs;
    if (!attrs || !attrs[0]) {
        pairs = sax_empty_attrs;
    } else {
        size_t np = 0;
        while (attrs[np * 2]) np++;
        pairs = rb_ary_new_capa((long)np);
        for (size_t i = 0; i < np; i++) {
            rb_ary_push(pairs, rb_assoc_new(
                rb_utf8_str_new_cstr(attrs[i * 2]),
                rb_utf8_str_new_cstr(attrs[i * 2 + 1])));
        }
    }
    rb_funcall(c->handler, id_sax_start_element, 2, n, pairs);
}

static void sax_cb_end_element(void* ud, const char* name)
{
    struct sax_ctx* c = ud;
    VALUE n = Qnil;
    if (RARRAY_LEN(c->names) > 0) {
        VALUE top = rb_ary_pop(c->names);
        if (RB_TYPE_P(top, T_STRING)) {
            long tl = RSTRING_LEN(top);
            size_t nl = strlen(name);
            /* Reuse the start_element name String only when it still
             * carries the engine's bytes (a handler that mutated the
             * String in place gets a fresh, correct one instead). */
            if ((size_t)tl == nl &&
                memcmp(RSTRING_PTR(top), name, nl) == 0)
                n = top;
        }
    }
    if (n == Qnil) n = rb_utf8_str_new_cstr(name);
    rb_funcall(c->handler, id_sax_end_element, 1, n);
}

static void sax_cb_characters(void* ud, const char* text, size_t len)
{
    struct sax_ctx* c = ud;
    rb_funcall(c->handler, id_sax_characters, 1,
               rb_utf8_str_new(text, len));
}

static void sax_cb_comment(void* ud, const char* comment)
{
    struct sax_ctx* c = ud;
    rb_funcall(c->handler, id_sax_comment, 1,
               rb_utf8_str_new_cstr(comment));
}

static void sax_cb_cdata(void* ud, const char* cdata)
{
    struct sax_ctx* c = ud;
    rb_funcall(c->handler, id_sax_cdata, 1, rb_utf8_str_new_cstr(cdata));
}

static void sax_cb_pi(void* ud, const char* target, const char* data)
{
    struct sax_ctx* c = ud;
    rb_funcall(c->handler, id_sax_pi, 2, sax_utf8_str(target),
               sax_pi_data_str(data));
}

static void sax_cb_start_prefix(void* ud, const char* prefix,
                                const char* uri)
{
    struct sax_ctx* c = ud;
    rb_funcall(c->handler, id_sax_start_prefix, 2, sax_utf8_str(prefix),
               sax_utf8_str(uri));
}

static void sax_cb_end_prefix(void* ud, const char* prefix)
{
    struct sax_ctx* c = ud;
    rb_funcall(c->handler, id_sax_end_prefix, 1, sax_utf8_str(prefix));
}

static void sax_cb_error(void* ud, const char* msg, int line, int col)
{
    struct sax_ctx* c = ud;
    rb_funcall(c->handler, id_sax_error, 3, rb_utf8_str_new_cstr(msg),
               INT2NUM(line), INT2NUM(col));
}

static void sax_handler_fill(struct engine_sax_handler* h,
                             struct sax_ctx* c)
{
    memset(h, 0, sizeof(*h));
    if (c->kinds & SK_START_DOC)
        h->start_document = sax_cb_start_document;
    if (c->kinds & SK_END_DOC)
        h->end_document = sax_cb_end_document;
    if (c->kinds & (SK_START_1ARG | SK_START_2ARG))
        h->start_element = sax_cb_start_element;
    if (c->kinds & SK_END_ELEM)
        h->end_element = sax_cb_end_element;
    if (c->kinds & SK_CHARS)
        h->characters = sax_cb_characters;
    if (c->kinds & SK_COMMENT)
        h->comment = sax_cb_comment;
    if (c->kinds & SK_CDATA)
        h->cdata = sax_cb_cdata;
    if (c->kinds & SK_PI)
        h->processing_instruction = sax_cb_pi;
    if (c->kinds & SK_START_PREFIX)
        h->start_prefix_mapping = sax_cb_start_prefix;
    if (c->kinds & SK_END_PREFIX)
        h->end_prefix_mapping = sax_cb_end_prefix;
    if (c->kinds & SK_ERROR)
        h->error = sax_cb_error;
}

static VALUE nf_sax_parse(VALUE self, VALUE handler, VALUE kinds,
                          VALUE string)
{
    struct engine_sax_handler h;
    struct sax_ctx c;
    int rc;
    (void)self;
    c.handler = handler;
    c.kinds = NUM2UINT(kinds);
    c.names = rb_ary_new();
    sax_handler_fill(&h, &c);
    rc = f_sax_parse(RSTRING_PTR(string), RSTRING_LEN(string), &h, &c);
    return INT2NUM(rc);
}

/* Streaming parser wrapper: the handler VALUE must stay live for
 * the parser's lifetime, so the ctx rides a TypedData with mark. */
struct sax_parser_obj {
    void* parser;
    struct engine_sax_handler h;
    struct sax_ctx c;
    int skip_flags;
    int flags_applied;
};

static void sax_parser_mark(void* p)
{
    struct sax_parser_obj* o = p;
    rb_gc_mark(o->c.handler);
    rb_gc_mark(o->c.names);
}

static void sax_parser_free(void* p)
{
    struct sax_parser_obj* o = p;
    if (o->parser)
        f_sax_pfree(o->parser);
    xfree(o);
}

static size_t sax_parser_size(const void* p)
{
    return sizeof(struct sax_parser_obj);
}

static const rb_data_type_t sax_parser_type = {
    "Leptris/XML/Native/SaxParser",
    {sax_parser_mark, sax_parser_free, sax_parser_size},
    0, 0, RUBY_TYPED_FREE_IMMEDIATELY
};

static VALUE nf_sax_parser_create(VALUE self, VALUE handler, VALUE kinds)
{
    struct sax_parser_obj* o;
    VALUE obj;
    (void)self;
    o = ALLOC(struct sax_parser_obj);
    o->c.handler = handler;
    o->c.kinds = NUM2UINT(kinds);
    o->c.names = rb_ary_new();
    o->skip_flags = 0;
    o->flags_applied = 0;
    sax_handler_fill(&o->h, &o->c);
    o->parser = f_sax_create(&o->h, &o->c);
    if (!o->parser) {
        xfree(o);
        return Qnil;
    }
    obj = TypedData_Wrap_Struct(c_sax_parser, &sax_parser_type, o);
    return obj;
}

static struct sax_parser_obj* sax_parser_unwrap(VALUE obj)
{
    struct sax_parser_obj* o;
    TypedData_Get_Struct(obj, struct sax_parser_obj, &sax_parser_type, o);
    return o;
}

static VALUE nf_sax_parser_feed(VALUE self, VALUE obj, VALUE chunk,
                                VALUE is_final)
{
    int rc;
    (void)self;
    rc = f_sax_feed(sax_parser_unwrap(obj)->parser, RSTRING_PTR(chunk),
                    RSTRING_LEN(chunk), RTEST(is_final) ? 1 : 0);
    return INT2NUM(rc);
}

static VALUE nf_sax_parser_set_skip_flags(VALUE self, VALUE obj,
                                          VALUE flags)
{
    struct sax_parser_obj* o;
    (void)self;
    o = sax_parser_unwrap(obj);
    o->skip_flags = NUM2UINT(flags);
    f_sax_set_flags(o->parser, (unsigned)o->skip_flags);
    return Qnil;
}

static VALUE nf_sax_parser_free(VALUE self, VALUE obj)
{
    struct sax_parser_obj* o;
    (void)self;
    o = sax_parser_unwrap(obj);
    if (o->parser) {
        f_sax_pfree(o->parser);
        o->parser = 0;
    }
    return Qnil;
}

/* leptris-ruby#572: the engine's capability descriptor as a plain
 * hash — libffi's small-struct value return proved unreliable across
 * ABIs, so the shim reads the C struct and returns the two fields
 * (raw bitset + descriptor version; bits append per #1905). */
static VALUE nf_capabilities(VALUE module) {
    VALUE hash = rb_hash_new();
    if (!f_capabilities) {
        rb_hash_aset(hash, ID2SYM(rb_intern("caps")), Qnil);
        rb_hash_aset(hash, ID2SYM(rb_intern("descriptor_version")), Qnil);
        return hash;
    }
    rb_caps_t c = f_capabilities();
    rb_hash_aset(hash, ID2SYM(rb_intern("caps")),
                 ULL2NUM(c.caps));
    rb_hash_aset(hash, ID2SYM(rb_intern("descriptor_version")),
                 UINT2NUM(c.descriptor_version));
    return hash;
}

/* leptris-ruby#582: the setup body is PRIVATE (static) so the
 * per-minor entry points call leptris's own code unconditionally.
 * MRI loads extensions into the global symbol scope on Linux —
 * when the per-minor entries called the exported `Init_native`,
 * a second gem's `Init_native` (loaded first) hijacked the call
 * and leptris's setup never ran (NativeNode undefined). The
 * exported plain `Init_native` stays only for the mkmf .def
 * contract; nothing in the gem loads it.
 *
 * leptris-ruby#793 closes the SAME hole one level up: the per-minor
 * SYMBOL NAMES were still shared across the tris gems (yeptris's
 * lib/yeptris/native_3_4.so, teptris's lib/teptris/native_3_4.so
 * and this gem's lib/leptris/xml/native_3_4.so all exported
 * `Init_native_3_4`), and dln.c dlopens every extension
 * RTLD_LAZY|RTLD_GLOBAL (ruby 3.4 dln.c:388) — on glibc the
 * first-loaded gem's global symbol answered dlsym for every later
 * gem, so `require "leptris/xml/native_3_4"` returned true while
 * running yeptris's setup: leptris's own layer never loaded. The
 * bundle is therefore GEM-NAMESPACED (leptris_native_<major>_
 * <minor>.so -> Init_leptris_native_<major>_<minor>) — a symbol no
 * sibling gem defines. */
static void leptris_native_setup(void)
{
    VALUE m_leptris, m_xml, m_native;

    /* Ractor support: this ext keeps no unsynchronized shared mutable
     * state — class caches are GC-marked immortals (never freed), the
     * per-document wrapper hashes are keyed by document and every
     * entry mutates only under the engine's document path. The
     * serialization scratches are Ractor-local (#2420). */
    rb_ext_ractor_safe(true);
    if (!native_scratch_key)
        native_scratch_key =
            rb_ractor_local_storage_ptr_newkey(&native_scratch_type);

    /* BEFORE any class definition — NativeNode/DocHandle/SaxParser
     * define against c_object. */
    c_object = rb_path2class("Object");
    c_arg_error = rb_path2class("ArgumentError");
    c_type_error = rb_path2class("TypeError");
    c_runtime_error = rb_path2class("RuntimeError");

    m_leptris = rb_define_module("Leptris");
    m_xml = rb_define_module_under(m_leptris, "XML");
    c_native_node = rb_define_class_under(m_xml, "NativeNode", c_object);
    rb_undef_alloc_func(c_native_node);

    id_iv_name = rb_intern("@name");
    id_iv_value = rb_intern("@value");
    id_iv_element = rb_intern("@element");
    id_iv_c_address = rb_intern("@c_address");
    id_iv_native_cache = rb_intern("@native_cache");
    id_iv_token_cache = rb_intern("@token_cache");
    id_iv_binding_cache = rb_intern("@wrapper_cache");
    id_iv_c_address = rb_intern("@c_address");
    id_iv_document = rb_intern("@document");
    id_iv_mx_context = rb_intern("@context");
    id_cs_factory = rb_intern("@cs_factory");
    id_af_factory = rb_intern("@af_factory");
    id_iv_mx_native = rb_intern("@native");
    id_iv_mx_adapter = rb_intern("@adapter");
    id_bulk_rows_mark = rb_intern("BulkIdentityRows");
    id_iv_parent = rb_intern("@parent");
    id_iv_structure_memoizable = rb_intern("@structure_memoizable");
    id_iv_native_fast = rb_intern("@native_fast");
    id_iv_pub_document = rb_intern("@pub_document");
    id_iv_addr_reads_fast = rb_intern("@addr_reads_fast");
    id_iv_node_type = rb_intern("@node_type");
    id_iv_version = rb_intern("@version");
    id_iv_readonly = rb_intern("@readonly");
    id_iv_freed = rb_intern("@freed");
    id_iv_c_ptr = rb_intern("@c_ptr");
    id_address = rb_intern("address");
    id_iv_nn_content = rb_intern("@nn_content");
    id_iv_nn_content_ver = rb_intern("@nn_content_ver");
    id_iv_nn_attrs = rb_intern("@nn_attrs");
    id_iv_nn_attrs_ver = rb_intern("@nn_attrs_ver");
    id_child_klasses = rb_intern("@nn_child_klasses");
    id_iv_doc_klass_map = rb_intern("@doc_klass_map");
    id_iv_doc_handle = rb_intern("@doc_handle");
    id_children_generation = rb_intern("@children_generation");
    id_doc_state_stamp = rb_intern("doc_state_stamp");
    id_children_ruby = rb_intern("__children_ruby");
    id_elements_ruby = rb_intern("__elements_ruby");
    id_text_ruby = rb_intern("__text_ruby");
    id_each_ruby = rb_intern("__each_ruby");
    id_nodes = rb_intern("@nodes");
    id_iv_parent_node = rb_intern("@parent_node");
    id_iv_prewrapped = rb_intern("@prewrapped");
    id_iv_adopted_gen = rb_intern("@adopted_gen");
    id_freed_new = rb_intern("new");
    id_alive = rb_intern("alive");
    c_readonly_error = rb_path2class("Leptris::XML::ReadOnlyError");
    c_use_after_free_error =
        rb_path2class("Leptris::XML::UseAfterFreeError");
    rb_gc_register_mark_object(c_readonly_error);
    rb_gc_register_mark_object(c_use_after_free_error);

    rb_define_singleton_method(c_native_node, "from", nn_from, 2);
    rb_define_singleton_method(c_native_node, "install_child_klasses",
                               nn_install_child_klasses, 1);
    rb_define_singleton_method(c_native_node, "create_element", nn_create_element, -1);
    rb_define_singleton_method(c_native_node, "create_text", nn_create_text, 2);
    rb_define_singleton_method(c_native_node, "set_root", nn_set_root, 2);
    rb_define_method(c_native_node, "create_child", nn_create_child, 1);
    rb_define_method(c_native_node, "append_child", nn_append_child, 1);
    rb_define_method(c_native_node, "add_child", nn_append_child, 1);
    rb_define_alias(c_native_node, "add_child_native", "add_child");
    rb_define_method(c_native_node, "address", nn_address, 0);
    rb_define_method(c_native_node, "document", nn_document, 0);
    rb_define_method(c_native_node, "attributes", nn_attributes, 0);
    rb_define_method(c_native_node, "line", nn_line, 0);
    rb_define_method(c_native_node, "byte_offset", nn_byte_offset, 0);
    rb_define_method(c_native_node, "name", nn_name, 0);
    rb_define_method(c_native_node, "content", nn_content, 0);
    rb_define_method(c_native_node, "content=", nn_content_set, 1);
    rb_define_method(c_native_node, "set_attribute", nn_set_attribute, 2);
    rb_define_method(c_native_node, "attribute", nn_attribute, 1);
    rb_define_alias(c_native_node, "[]", "attribute");
    /* Unshadowed aliases for consumers whose contract modules shadow
     * attribute/content: a plain call resolves to these at normal
     * method-cache cost instead of UnboundMethod#bind_call. */
    rb_define_alias(c_native_node, "attr_read", "attribute");
    rb_define_alias(c_native_node, "text_read", "content");
    rb_define_alias(c_native_node, "name_read", "name");
    rb_define_method(c_native_node, "children", nn_children, 0);
    rb_define_method(c_native_node, "add_element_full",
                     nn_add_element_full, 3);
    rb_define_alias(c_native_node, "children_read", "children");
    /* Unshadowed write face (the add_child_native pattern): the
     * registered Identity klasses shadow content= with the
     * facade; consumers plain-dispatch here for the one-frame
     * text write. */
    rb_define_alias(c_native_node, "set_text_native", "content=");
    rb_define_method(c_native_node, "element_children", nn_element_children, 0);
    rb_define_method(c_native_node, "next_sibling", nn_next_sibling, 0);
    rb_define_method(c_native_node, "parent", nn_parent, 0);
    rb_define_method(c_native_node, "node_type", nn_type_sym, 0);
    rb_define_method(c_native_node, "contract_prime", nn_contract_prime, 2);
    rb_define_method(c_native_node, "contract_primed?", nn_contract_primed_p, 0);
    rb_define_method(c_native_node, "contract_context", nn_contract_context, 0);
    rb_define_method(c_native_node, "contract_adapter", nn_contract_adapter, 0);
    rb_define_method(c_native_node, "contract_native", nn_contract_native, 0);
    rb_define_method(c_native_node, "contract_native_set",
                     nn_contract_native_set, 1);
    rb_define_method(c_native_node, "contract_node_type",
                     nn_contract_node_type, 0);
    rb_define_method(c_native_node, "contract_node_type_set",
                     nn_contract_node_type_set, 1);
    rb_define_method(c_native_node, "contract_parent", nn_contract_parent, 0);
    rb_define_method(c_native_node, "contract_parent_set",
                     nn_contract_parent_set, 1);
    rb_define_method(c_native_node, "contract_stamp", nn_contract_stamp, 0);
    rb_define_method(c_native_node, "contract_stamp_set",
                     nn_contract_stamp_set, 1);
    rb_define_method(c_native_node, "contract_children",
                     nn_contract_children, 0);
    rb_define_method(c_native_node, "contract_children_set",
                     nn_contract_children_set, 1);
    rb_define_method(c_native_node, "contract_children_gen",
                     nn_contract_children_gen, 0);
    rb_define_method(c_native_node, "contract_children_gen_set",
                     nn_contract_children_gen_set, 1);
    rb_define_singleton_method(c_native_node, "resolve!",
                               leptris_native_resolve_rb, 1);

    m_native = rb_define_module_under(m_xml, "Native");
    m_native_sentinel = m_native;
    rb_define_module_function(m_native, "fast_name", nf_name, 1);
    rb_define_module_function(m_native, "name_equals", nf_name_equals, 2);
    id_sax_start_document = rb_intern("start_document");
    id_sax_end_document = rb_intern("end_document");
    id_sax_start_element = rb_intern("start_element");
    id_sax_end_element = rb_intern("end_element");
    id_sax_characters = rb_intern("characters");
    id_sax_comment = rb_intern("comment");
    id_sax_cdata = rb_intern("cdata_block");
    id_sax_pi = rb_intern("processing_instruction");
    id_sax_start_prefix = rb_intern("start_prefix_mapping");
    id_sax_end_prefix = rb_intern("end_prefix_mapping");
    id_sax_error = rb_intern("error");
    sax_empty_attrs = rb_obj_freeze(rb_ary_new());
    /* A static C global is invisible to the GC — pin the shared
     * frozen empty attrs array (leptris-ruby#2604). */
    rb_gc_register_mark_object(sax_empty_attrs);
    c_sax_parser = rb_define_class_under(m_native, "SaxParser",
                                         c_object);
    rb_define_module_function(m_native, "sax_parse", nf_sax_parse, 3);
    rb_define_module_function(m_native, "capabilities",
                              nf_capabilities, 0);
    rb_define_module_function(m_native, "sax_parser_create",
                              nf_sax_parser_create, 2);
    rb_define_module_function(m_native, "sax_parser_feed",
                              nf_sax_parser_feed, 3);
    rb_define_module_function(m_native, "sax_parser_set_skip_flags",
                              nf_sax_parser_set_skip_flags, 2);
    rb_define_module_function(m_native, "sax_parser_free",
                              nf_sax_parser_free, 1);
    rb_define_module_function(m_native, "fast_element_text", nf_element_text, 1);
    rb_define_module_function(m_native, "fast_attribute", nf_attribute, 2);
    rb_define_module_function(m_native, "fast_prefix", nf_prefix, 1);
    rb_define_module_function(m_native, "fast_attribute2", nf_fast_attribute2, 2);
    rb_define_module_function(m_native, "ns_lift_needed?", nf_ns_lift_needed, 1);
    rb_define_module_function(m_native, "append_binding_children",
                              nf_append_binding_children, 3);
    rb_define_module_function(m_native, "append_binding_child",
                              nf_append_binding_child, 3);
    rb_define_module_function(m_native, "set_binding_attribute",
                              nf_set_binding_attribute, 4);
    rb_define_module_function(m_native, "define_hot_readers",
                              nf_define_hot_readers, 1);
    rb_define_module_function(m_native, "define_hot_text",
                              nf_define_hot_text, 1);
    rb_define_module_function(m_native, "define_hot_children",
                              nf_define_hot_children, 3);
    rb_define_module_function(m_native, "define_hot_element_children",
                              nf_define_hot_element_children, 3);
    rb_define_module_function(m_native, "define_node_set_each",
                              nf_define_node_set_each, 1);
    rb_define_module_function(m_native, "serialize_epoch",
                              nf_serialize_epoch, 0);
    rb_define_module_function(m_native, "bump_serialize_epoch",
                              nf_bump_serialize_epoch, 0);
    rb_define_module_function(m_native, "bind_consumer_contract",
                              nf_bind_consumer_contract, 3);
    rb_define_module_function(m_native, "insert_binding_child",
                              nf_insert_binding_child, 4);
    rb_define_module_function(m_native, "at_xpath_first",
                              nf_at_xpath_first, 2);
    rb_define_module_function(m_native, "materialize_xpath",
                              nf_materialize_xpath, 2);
    rb_define_module_function(m_native, "xpath_result_rows_bulk",
                              nf_xpath_result_rows_bulk, -1);
    rb_define_module_function(m_native, "set_binding_name",
                              nf_set_binding_name, 3);
    rb_define_module_function(m_native, "set_binding_text",
                              nf_set_binding_text, 3);
    rb_define_module_function(m_native, "unlink_binding_node",
                              nf_unlink_binding_node, 2);
    rb_define_module_function(m_native, "traverse_binding",
                              nf_traverse_binding, 2);
    rb_define_module_function(m_native, "visit_binding",
                              nf_visit_binding, 2);
    rb_define_module_function(m_native, "visit_entering_binding",
                              nf_visit_entering_binding, 2);
    rb_define_module_function(m_native, "fast_text_content",
                              nf_fast_text_content, 1);
    rb_define_module_function(m_native, "fast_comment_content",
                              nf_fast_comment_content, 1);
    rb_define_module_function(m_native, "fast_cdata_content",
                              nf_fast_cdata_content, 1);
    rb_define_module_function(m_native, "fast_pi_target",
                              nf_fast_pi_target, 1);
    rb_define_module_function(m_native, "fast_pi_data",
                              nf_fast_pi_data, 1);
    rb_define_module_function(m_native, "fast_path",
                              nf_fast_path, 1);
    rb_define_module_function(m_native, "first_element_child",
                              nf_first_element_child, 2);
    rb_define_module_function(m_native, "last_element_child",
                              nf_last_element_child, 2);
    rb_define_module_function(m_native, "copy_binding_element",
                              nf_copy_binding_element, 2);
    rb_define_module_function(m_native, "set_binding_root",
                              nf_set_binding_root, 2);
    rb_define_module_function(m_native, "parse_binding_document",
                              nf_parse_binding_document, -1);
    rb_define_module_function(m_native, "parse_fragment_addr",
                              nf_parse_fragment_addr, 2);
    rb_define_module_function(m_native, "append_markup",
                              nf_append_markup, 3);
    rb_define_module_function(m_native, "fast_inner_xml",
                              nf_fast_inner_xml, 1);
    rb_define_module_function(m_native, "snapshot_subtree",
                              nf_snapshot_subtree, 2);
    rb_define_module_function(m_native, "snapshot_rows",
                              nf_snapshot_rows, 2);
    rb_define_module_function(m_native, "walk_columnar",
                              nf_walk_columnar, 1);
    rb_define_module_function(m_native, "children_tokens",
                        nf_children_tokens, 1);
    rb_define_module_function(m_native, "walk_addresses",
                              nf_walk_addresses, 1);
    rb_define_module_function(m_native, "children_addrs",
                              nf_children_addrs, 1);
    rb_define_module_function(m_native, "attribute_pairs",
                              nf_attribute_pairs, 2);
    rb_define_module_function(m_native, "plan_structs",
                              nf_plan_structs, 3);
    rb_define_module_function(m_native, "attribute_rows",
                              nf_attribute_rows, 2);
    rb_define_module_function(m_native, "attribute_packet",
                              nf_attribute_packet, 2);
    rb_define_module_function(m_native, "create_element_with_attrs",
                              nf_create_element_with_attrs, 4);
    rb_define_module_function(m_native, "register_doc_klasses",
                              nf_register_doc_klasses, 2);
    rb_define_module_function(m_native,
                              "create_element_with_attrs_wrapped",
                              nf_create_element_with_attrs_wrapped, 4);
    rb_define_module_function(m_native, "plan_structs_typed?",
                              nf_plan_structs_typed_p, 0);
    rb_define_module_function(m_native, "doc_handle_attach",
                              nf_doc_handle_attach, 1);
    rb_define_module_function(m_native, "doc_handle_release",
                              nf_doc_handle_release, 1);
    rb_define_module_function(m_native, "create_binding_document",
                              nf_create_binding_document, 0);
    rb_define_module_function(m_native, "build_subtree",
                              nf_build_subtree, 3);
    rb_define_module_function(m_native, "build_document",
                              nf_build_document, 1);
    c_doc_handle = rb_define_class_under(m_xml, "DocHandle", c_object);
    rb_undef_alloc_func(c_doc_handle);
    c_result_handle = rb_define_class_under(m_xml, "XPathResultHandle",
                                            c_object);
    rb_undef_alloc_func(c_result_handle);
    rb_define_module_function(m_native, "result_handle_wrap",
                              nf_result_handle_wrap, 1);
    rb_define_module_function(m_native, "bulk_attributes", nf_bulk_attributes, 1);
    rb_define_module_function(m_native, "bulk_attr_faces",
                              nf_bulk_attr_faces, 2);
    rb_define_module_function(m_native, "create_binding_element",
                              nf_create_binding_element, 3);
    rb_define_module_function(m_native, "create_binding_text",
                              nf_create_binding_text, 2);
    rb_define_module_function(m_native, "bulk_children", nf_bulk_children, 2);
    rb_define_module_function(m_native, "bulk_element_children",
                              nf_bulk_element_children, 2);
    rb_define_module_function(m_native, "bulk_xpath", nf_bulk_xpath, 2);
    rb_define_module_function(m_native, "fast_document_xml",
                              nf_fast_document_xml, 4);
    rb_define_module_function(m_native, "fast_element_xml",
                              nf_fast_element_xml, 4);
    rb_define_module_function(m_native, "last_error", nf_last_error, 0);
    rb_define_module_function(m_native, "node_type", nf_node_type, 1);
    rb_define_module_function(m_native, "node_parent", nf_node_parent, 2);
    rb_define_module_function(m_native, "node_next_sibling",
                              nf_node_next_sibling, 2);
    rb_define_module_function(m_native, "node_previous_sibling",
                              nf_node_previous_sibling, 2);
    rb_define_module_function(m_native, "node_first_child",
                              nf_node_first_child, 2);
    rb_define_module_function(m_native, "document_root", nf_document_root, 1);
    rb_define_module_function(m_native, "freeze_document",
                              nf_freeze_binding_document, 1);
    rb_define_module_function(m_native, "free_document",
                              nf_free_binding_document, 1);
    rb_define_module_function(m_native, "result_type", nf_result_type, 1);
    rb_define_module_function(m_native, "result_count", nf_result_count, 1);
    rb_define_module_function(m_native, "result_boolean", nf_result_boolean, 1);
    rb_define_module_function(m_native, "result_number", nf_result_number, 1);
    rb_define_module_function(m_native, "result_string", nf_result_string, 1);
    rb_define_module_function(m_native, "result_free", nf_result_free, 1);
    rb_define_module_function(m_native, "result_at", nf_result_at, 3);
    rb_define_module_function(m_native, "fast_namespace", nf_fast_namespace, 1);
    rb_define_module_function(m_native, "fast_namespace_definitions",
                              nf_fast_namespace_definitions, 1);
    rb_define_module_function(m_native, "fast_document_xml_ext",
                              nf_fast_document_xml_ext, 9);
    rb_define_module_function(m_native, "fast_element_xml_ext",
                              nf_fast_element_xml_ext, 9);
    rb_define_module_function(m_native, "fast_element_html",
                              nf_fast_element_html, 1);
    rb_define_module_function(m_native, "fast_document_html",
                              nf_fast_document_html, 1);
}

/* MRI derives a C extension's init symbol from the require
 * feature's basename cut at the first dot. The per-minor artifacts
 * are therefore named dot-free (leptris_native_3_3.so /
 * leptris_native_3_1.bundle etc.), and each needs its exact init
 * name exported. Defined unconditionally on every platform since
 * ruby#476: the darwin/Linux per-minor bundles
 * (leptris_native_<minor>) resolve these too — an artifact only
 * ever loads under the Ruby minor it was built against. Each entry
 * calls the PRIVATE setup directly (#582): routing through the
 * exported `Init_native` let whichever gem defined that symbol
 * first win the call on Linux's flat namespace.
 *
 * The GEM-NAME prefix is load-bearing (#793): the previous
 * Init_native_<minor> spelling was shared by all three tris gems,
 * and under dln.c's RTLD_GLOBAL dlopen the first-loaded gem's
 * symbol answered our require too — leptris's setup never ran.
 * Init_leptris_native_<minor> is defined by this gem alone. */
LEPTRIS_INIT_EXPORT void Init_leptris_native_3_1(void) { leptris_native_setup(); }
LEPTRIS_INIT_EXPORT void Init_leptris_native_3_2(void) { leptris_native_setup(); }
LEPTRIS_INIT_EXPORT void Init_leptris_native_3_3(void) { leptris_native_setup(); }
LEPTRIS_INIT_EXPORT void Init_leptris_native_3_4(void) { leptris_native_setup(); }
LEPTRIS_INIT_EXPORT void Init_leptris_native_4_0(void) { leptris_native_setup(); }
LEPTRIS_INIT_EXPORT void Init_leptris_native_4_1(void) { leptris_native_setup(); }
/* Ruby 4.2 (ruby-head, #833): the source gem compiles a 4_2 bundle on
 * ruby-head; without this entry its require warned "undefined symbol:
 * Init_leptris_native_4_2" and fell back to FFI. */
LEPTRIS_INIT_EXPORT void Init_leptris_native_4_2(void) { leptris_native_setup(); }

/* The plain entry stays exported for the mkmf .def contract (see
 * the LEPTRIS_INIT_EXPORT note); the gem's own loader only ever
 * requires the per-minor bundles. Nothing in the tris family
 * requires a feature whose basename is `native`, so this symbol is
 * inert at load time — the collision lived in the per-minor names
 * above (#793). */
LEPTRIS_INIT_EXPORT void Init_native(void) { leptris_native_setup(); }
