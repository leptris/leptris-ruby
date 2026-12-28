# frozen_string_literal: true

# Owns the SerializeOptions lifecycle and the owned-string read for
# document and subtree serialization/canonicalization. Document and
# Element expose one-line methods over this module — the options
# struct, the encoding anchor, the C call, and the read-and-free all
# live here.
module Leptris::XML::Serialization
  # The default options struct (indent 0, declaration on, no encoding
  # override) is constant: build it once and reuse its pointer on the
  # fast path instead of allocating a fresh struct per call.
  DEFAULT_OPTIONS, _default_anchor = begin
    opts = Leptris::XML::FFI::SerializeOptions.new
    opts[:indent] = 0
    opts[:xml_declaration] = 1
    opts[:encoding] = nil
    [opts, nil]
  end
  private_constant :DEFAULT_OPTIONS

  # Bound serializer entries, hoisted: Element#to_xml and the
  # inner_html per-child loop passed FFI.method(:...) — one Method
  # allocation per serialized child.
  ELEMENT_SERIALIZE_INTO =
    Leptris::XML::FFI.method(:leptris_element_serialize_into)
  DOCUMENT_SERIALIZE_INTO =
    Leptris::XML::FFI.method(:leptris_document_serialize_into)
  # Public within the library: Element#to_xml and Document#to_xml
  # pass the hoisted bound methods straight through.

  # Ractor access (leptris-ruby#735): a Ractor may only read a
  # constant whose value is Ractor.shareable?; FFI option structs and
  # bound FFI methods are not. The main Ractor keeps the hoisted
  # constants; a child Ractor builds and caches its own copy in
  # Ractor-local storage (the same storage shape Searchable uses).
  def self.main_ractor?
    return true unless defined?(Ractor)
    return Ractor.main? if Ractor.respond_to?(:main?)

    Ractor.current.equal?(Ractor.main)
  end
  private_class_method :main_ractor?

  def self.ractor_local(key)
    Ractor.current[key] ||= yield
  end
  private_class_method :ractor_local

  # Bound FFI serializer entries, per Ractor: Element#to_xml and
  # Document#to_xml pass these through.
  def self.element_serialize_into
    return ELEMENT_SERIALIZE_INTO if main_ractor?

    ractor_local(:__leptris_element_serialize_into__) do
      Leptris::XML::FFI.method(:leptris_element_serialize_into)
    end
  end

  def self.document_serialize_into
    return DOCUMENT_SERIALIZE_INTO if main_ractor?

    ractor_local(:__leptris_document_serialize_into__) do
      Leptris::XML::FFI.method(:leptris_document_serialize_into)
    end
  end

  def self.default_options
    return DEFAULT_OPTIONS if main_ractor?

    ractor_local(:__leptris_default_options__) do
      opts = Leptris::XML::FFI::SerializeOptions.new
      opts[:indent] = 0
      opts[:xml_declaration] = 1
      opts[:encoding] = nil
      opts
    end
  end
  private_class_method :default_options

  # Document XML output must override an HTML document's default
  # serialization method. Element serialization already defaults to XML.
  XML_METHOD_EXT = begin
    ext = Leptris::XML::FFI::SerializeExtStruct.new
    ext[:html_method] = -1
    ext
  end
  private_constant :XML_METHOD_EXT

  def self.xml_method_ext
    return XML_METHOD_EXT if main_ractor?

    ractor_local(:__leptris_xml_method_ext__) do
      ext = Leptris::XML::FFI::SerializeExtStruct.new
      ext[:html_method] = -1
      ext
    end
  end
  private_class_method :xml_method_ext

  # +ffi_function+ is a bound _serialize_into function. The buffer
  # cycle lives at the FFI seam (FFI.serialize_into_string); this
  # module owns only options selection and construction.
  # Native document serialization by address — one C dispatch, no
  # FFI::Pointer mint for documents that never cross the FFI seam.
  # Callers check NATIVE_FAST; the FFI lane stays in to_xml.
  def self.document_xml(address, indent: 0, no_decl: false, encoding: nil)
    Leptris::XML::Native.fast_document_xml(
      address, indent.to_i, !no_decl, encoding)
  end

  def self.to_xml(ffi_function, c_ptr, indent: 0, no_decl: false, encoding: nil)
    # TODO.perf/04+36: the whole sized-buffer cycle in the ext —
    # one C dispatch, no options marshaling, no Ruby buffer
    # management; encoding rides the face (nil -> no override).
    function_name = ffi_function.name
    if defined?(Leptris::XML::NATIVE_FAST)
      decl = !no_decl
      return Leptris::XML::Native.fast_element_xml(
        c_ptr.address, indent.to_i, decl, encoding) if
        function_name == :leptris_element_serialize_into
      return document_xml(
        c_ptr.address, indent: indent, no_decl: no_decl, encoding: encoding) if
        function_name == :leptris_document_serialize_into
    end
    opts =
      if indent.to_i.zero? && !no_decl && encoding.nil?
        default_options
      else
        opts, _encoding_anchor = build_options(
          indent: indent, no_decl: no_decl, encoding: encoding)
        opts
      end
    if function_name == :leptris_document_serialize_into
      ext = xml_method_ext
      return Leptris::XML::FFI.read_owned_string(
        Leptris::XML::FFI.leptris_document_serialize_ext_sized(
          c_ptr, opts.pointer, ext.pointer, ext.size))
    end
    Leptris::XML::FFI.serialize_into_string(ffi_function, c_ptr, opts.pointer)
  end

  # Default-options element serialization for inner_html's per-child
  # loop: no kwargs, no options rebuild, no method allocation —
  # one FFI fast-path dispatch per child.
  # Document HTML serialization (libleptris 1.9.225, #1311): the
  # native HTML mode — voids unclosed, raw-text script/style,
  # explicit closes, no declaration, DOCTYPE first. With +indent+
  # (spaces per level) or +indent_text+ (a unit string like "\t"),
  # the ext serializer runs method="html" layout over the standard
  # indent machinery (moxml#354 / leptris#1635): line breaks around
  # block/element children per the HTML element table, raw-text and
  # mixed content verbatim.
  def self.document_html(c_ptr, indent: 0, indent_text: nil)
    if indent.to_i.zero? && indent_text.nil?
      return Leptris::XML::FFI.read_owned_string(
        Leptris::XML::FFI.leptris_document_serialize_html(c_ptr, nil))
    end

    opts, _encoding_anchor = build_options(indent: indent, no_decl: true)
    ext = Leptris::XML::FFI::SerializeExtStruct.new
    ext[:html_method] = 1
    ext[:indent_html] = 1
    unit_anchor = nil
    if indent_text
      unit_anchor = ::FFI::MemoryPointer.from_string(indent_text.to_s)
      ext[:indent_unit] = unit_anchor
    end
    Leptris::XML::FFI.read_owned_string(
      Leptris::XML::FFI.leptris_document_serialize_ext_sized(
        c_ptr, opts.pointer, ext.pointer, ext.size))
  end

  # Element-level HTML mode through the ext serializer (the
  # html_method tri-state forces HTML regardless of the document
  # flavor).
  HTML_METHOD_EXT = begin
    ext = Leptris::XML::FFI::SerializeExtStruct.new
    ext[:indent_text] = 0
    ext[:indent_unit] = nil
    ext[:expand_empty] = 0
    ext[:html_method] = 1
    ext
  end
  private_constant :HTML_METHOD_EXT

  def self.html_method_ext
    return HTML_METHOD_EXT if main_ractor?

    ractor_local(:__leptris_html_method_ext__) do
      ext = Leptris::XML::FFI::SerializeExtStruct.new
      ext[:indent_text] = 0
      ext[:indent_unit] = nil
      ext[:expand_empty] = 0
      ext[:html_method] = 1
      ext
    end
  end
  private_class_method :html_method_ext

  def self.element_html(c_ptr)
    ext = html_method_ext
    Leptris::XML::FFI.read_owned_string(
      Leptris::XML::FFI.leptris_element_serialize_ext(
        c_ptr, nil, ext.pointer))
  end

  def self.element_xml_default(c_ptr)
    return Leptris::XML::Native.fast_element_xml(c_ptr.address, 0, true,
                                                  nil) if
      defined?(Leptris::XML::NATIVE_FAST)
    Leptris::XML::FFI.serialize_into_string(
      element_serialize_into, c_ptr, default_options.pointer)
  end

  # Element serialization with expand_empty (libleptris 1.9.95,
  # #882): empty elements emit <a></a> instead of <a/> — the
  # inverse of libxml2's XML_SAVE_NO_EMPTY, through the element
  # ext entry (the sized form keeps older ext allocations safe).
  EXPAND_EMPTY_EXT = begin
    ext = Leptris::XML::FFI::SerializeExtStruct.new
    ext[:indent_text] = 0
    ext[:indent_unit] = nil
    ext[:expand_empty] = 1
    ext
  end
  private_constant :EXPAND_EMPTY_EXT

  def self.expand_empty_ext
    return EXPAND_EMPTY_EXT if main_ractor?

    ractor_local(:__leptris_expand_empty_ext__) do
      ext = Leptris::XML::FFI::SerializeExtStruct.new
      ext[:indent_text] = 0
      ext[:indent_unit] = nil
      ext[:expand_empty] = 1
      ext
    end
  end
  private_class_method :expand_empty_ext

  def self.element_xml_expand_empty(c_ptr)
    opts = default_options
    ext = expand_empty_ext
    str_ptr = Leptris::XML::FFI.leptris_element_serialize_ext_sized(
      c_ptr, opts.pointer, ext.pointer, ext.size)
    Leptris::XML::FFI.read_owned_string(str_ptr)
  end

  # Display-form document serialization (libleptris 1.9.9, #129):
  # the ext struct's indent_text hands ALL whitespace to the
  # formatter — text and mixed content indent too. Display-oriented:
  # the output is NOT guaranteed to round-trip byte-exactly.
  INDENT_TEXT_EXT = begin
    ext = Leptris::XML::FFI::SerializeExtStruct.new
    ext[:indent_text] = 1
    ext[:html_method] = -1
    ext
  end
  private_constant :INDENT_TEXT_EXT

  def self.indent_text_ext
    return INDENT_TEXT_EXT if main_ractor?

    ractor_local(:__leptris_indent_text_ext__) do
      ext = Leptris::XML::FFI::SerializeExtStruct.new
      ext[:indent_text] = 1
      ext[:html_method] = -1
      ext
    end
  end
  private_class_method :indent_text_ext

  def self.to_xml_display(c_ptr, indent: 0, no_decl: false, encoding: nil)
    opts, encoding_anchor = build_options(
      indent: indent, no_decl: no_decl, encoding: encoding)
    ext = indent_text_ext
    str_ptr = Leptris::XML::FFI.leptris_document_serialize_ext_sized(
      c_ptr, opts.pointer, ext.pointer, ext.size)
    Leptris::XML::FFI.read_owned_string(str_ptr)
  end

  # Indent-unit serialization (libleptris 1.9.22, #633 —
  # leptris-ruby#109): Nokogiri's indent_text semantics — the unit
  # string replaces the default spaces, repeated `indent` times per
  # depth level, standard layout otherwise. The engine emits ONE
  # copy of the unit string per level (options->indent is ignored
  # when a unit is set), so the binding multiplies unit x indent to
  # reach Nokogiri's repeat count.
  def self.to_xml_indent_unit(c_ptr, unit, indent: 0, no_decl: false,
                              encoding: nil)
    opts, encoding_anchor = build_options(
      indent: indent, no_decl: no_decl, encoding: encoding)
    ext = Leptris::XML::FFI::SerializeExtStruct.new
    unit_anchor = ::FFI::MemoryPointer.from_string(
      indent.positive? ? unit.to_s * indent : unit.to_s)
    ext[:indent_unit] = unit_anchor
    ext[:html_method] = -1
    str_ptr = Leptris::XML::FFI.leptris_document_serialize_ext_sized(
      c_ptr, opts.pointer, ext.pointer, ext.size)
    Leptris::XML::FFI.read_owned_string(str_ptr)
  end

  # +ffi_function+ is a bound FFI function taking
  # (c_ptr, version, mode, ns_ptr, flags): leptris_c14n_canonicalize_ex
  # or leptris_c14n_canonicalize_subtree_ex.
  def self.canonicalize(ffi_function, c_ptr, version:, mode:,
                        inclusive_namespaces: nil, with_comments: false)
    ns_ptr, _ns_anchor = Leptris::XML::CStringArray.to_c(inclusive_namespaces)
    str_ptr = ffi_function.call(c_ptr, version, mode, ns_ptr, with_comments ? 1 : 0)
    Leptris::XML::FFI.read_owned_string(str_ptr)
  end

  # XML-escapes text content for inner_html: & first, then < >
  # and CR (libxml2 emits &#xD; for a bare carriage return).
  ESCAPE_TEXT = {
    "&" => "&amp;", "<" => "&lt;", ">" => "&gt;", "\r" => "&#xD;",
  }.freeze
  private_constant :ESCAPE_TEXT
  ESCAPE_TEXT_RE = /[&<>\r]/.freeze
  private_constant :ESCAPE_TEXT_RE

  def self.escape_text(string)
    string.gsub(ESCAPE_TEXT_RE, ESCAPE_TEXT)
  end

  # Element-face indent unit (leptris-ruby#109 residual 2): no
  # element-level ext-serialize entry exists yet, so the unit path
  # copies the subtree into a fresh document via Document.copy_of
  # (the single copy seam) and serializes that document without a
  # declaration — identical output to the element serializer for
  # the standard layout, with the unit and every child kind intact.
  def self.to_xml_element_unit(element, unit, indent: 0)
    document = Leptris::XML::Document.copy_of(element).document
    begin
      to_xml_indent_unit(document.c_ptr, unit,
                         indent: indent, no_decl: true)
    ensure
      document.free
    end
  end

  # Builds a SerializeOptions struct. Returns [opts, encoding_anchor];
  # the anchor must stay referenced while opts is in an FFI call.
  def self.build_options(indent: 0, no_decl: false, encoding: nil)
    opts = Leptris::XML::FFI::SerializeOptions.new
    opts[:indent] = indent.to_i
    opts[:xml_declaration] = no_decl ? 0 : 1
    encoding_anchor = nil
    if encoding
      encoding_anchor = ::FFI::MemoryPointer.from_string(encoding.to_s)
      opts[:encoding] = encoding_anchor
    end
    [opts, encoding_anchor]
  end
end
