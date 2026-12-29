# frozen_string_literal: true

# The single dispatch seam for the binding-level engine calls that
# the native read layer took over from the FFI surface (#787).
# Every method answers through the direct-ABI face when the
# compiled bundle is loaded, and through the portable FFI face
# otherwise (ruby-platform gem without a compiler, LEPTRIS_NO_NATIVE=1).
# The Native module is named ONLY inside the NATIVE_FAST arm, so a
# degraded install resolves the FFI arm with no NameError (#799).
module Leptris::XML::NativeSeam
  module_function

  def last_error
    if defined?(Leptris::XML::NATIVE_FAST)
      Leptris::XML::Native.last_error.to_s
    else
      Leptris::XML::FFI.leptris_last_error.to_s
    end
  end

  def node_type(c_ptr)
    if defined?(Leptris::XML::NATIVE_FAST)
      Leptris::XML::Native.node_type(c_ptr.address)
    else
      Leptris::XML::FFI.leptris_node_get_type(c_ptr)
    end
  end

  def node_parent(document, node, parent: nil)
    if defined?(Leptris::XML::NATIVE_FAST) && document
      Leptris::XML::Native.node_parent(document, node.c_address)
    else
      raw = Leptris::XML::FFI.leptris_node_parent(node.c_ptr)
      raw.null? ? nil : Leptris::XML::Node.wrap(raw, document, parent: parent)
    end
  end

  def node_next_sibling(document, node, parent: nil)
    if defined?(Leptris::XML::NATIVE_FAST) && document
      Leptris::XML::Native.node_next_sibling(document, node.c_address)
    else
      raw = Leptris::XML::FFI.leptris_node_next_sibling(node.c_ptr)
      raw.null? ? nil : Leptris::XML::Node.wrap(raw, document, parent: parent)
    end
  end

  def node_previous_sibling(document, node, parent: nil)
    if defined?(Leptris::XML::NATIVE_FAST) && document
      Leptris::XML::Native.node_previous_sibling(document, node.c_address)
    else
      raw = Leptris::XML::FFI.leptris_node_previous_sibling(node.c_ptr)
      raw.null? ? nil : Leptris::XML::Node.wrap(raw, document, parent: parent)
    end
  end

  def node_first_child(document, node, parent: nil)
    if defined?(Leptris::XML::NATIVE_FAST) && document
      Leptris::XML::Native.node_first_child(document, node.c_address)
    else
      raw = Leptris::XML::FFI.leptris_node_first_child(node.c_ptr)
      raw.null? ? nil : Leptris::XML::Node.wrap(raw, document, parent: parent)
    end
  end

  def document_root(document)
    if defined?(Leptris::XML::NATIVE_FAST)
      Leptris::XML::Native.document_root(document)
    else
      raw = Leptris::XML::FFI.leptris_document_root(document.c_ptr)
      raw.null? ? nil : Leptris::XML::Node.wrap(raw, document)
    end
  end

  def document_freeze(document)
    if defined?(Leptris::XML::NATIVE_FAST)
      Leptris::XML::Native.freeze_document(document)
    else
      Leptris::XML::FFI.leptris_document_freeze(document.c_ptr)
    end
  end

  # Document#free: the native arm unabsorbed + freed + detached the
  # lifetime handle in one C dispatch; the FFI arm runs the caller's
  # portable release block.
  def release_document(document)
    if defined?(Leptris::XML::NATIVE_FAST)
      Leptris::XML::Native.free_document(document)
    else
      yield
    end
  end

  def element_attribute(element, name)
    if defined?(Leptris::XML::NATIVE_FAST)
      Leptris::XML::Native.fast_attribute(element.c_address, name)
    else
      Leptris::XML::FFI.leptris_element_attribute(element.c_ptr, name)
    end
  end

  def element_prefix(element)
    if defined?(Leptris::XML::NATIVE_FAST)
      Leptris::XML::Native.fast_prefix(element.c_address)
    else
      result = Leptris::XML::FFI.leptris_element_prefix(element.c_ptr)
      result if result && !result.empty?
    end
  end

  def element_namespace(element)
    if defined?(Leptris::XML::NATIVE_FAST)
      Leptris::XML::Native.fast_namespace(element.c_address)
    else
      Leptris::XML::FFI.leptris_element_namespace(element.c_ptr)
    end
  end

  # Flat [prefix, uri, ...] pairs; the caller shapes Namespace
  # objects. The native arm walks the declarations in one crossing.
  def element_namespace_definitions(element)
    if defined?(Leptris::XML::NATIVE_FAST)
      Leptris::XML::Native.fast_namespace_definitions(element.c_address)
    else
      ptr = element.c_ptr
      count = Leptris::XML::FFI.leptris_element_namespace_count(ptr)
      (0...count).flat_map do |i|
        [Leptris::XML::FFI.leptris_element_namespace_decl_prefix(ptr, i),
         Leptris::XML::FFI.leptris_element_namespace_decl_uri(ptr, i)]
      end
    end
  end

  def xpath_result_type(result_ptr)
    if defined?(Leptris::XML::NATIVE_FAST)
      Leptris::XML::Native.result_type(result_ptr.address)
    else
      Leptris::XML::FFI.leptris_xpath_result_type(result_ptr)
    end
  end

  def xpath_result_count(result_ptr)
    if defined?(Leptris::XML::NATIVE_FAST)
      Leptris::XML::Native.result_count(result_ptr.address)
    else
      Leptris::XML::FFI.leptris_xpath_result_count(result_ptr)
    end
  end

  def xpath_result_boolean(result_ptr)
    if defined?(Leptris::XML::NATIVE_FAST)
      Leptris::XML::Native.result_boolean(result_ptr.address)
    else
      Leptris::XML::FFI.leptris_xpath_result_boolean(result_ptr) != 0
    end
  end

  def xpath_result_number(result_ptr)
    if defined?(Leptris::XML::NATIVE_FAST)
      Leptris::XML::Native.result_number(result_ptr.address)
    else
      Leptris::XML::FFI.leptris_xpath_result_number(result_ptr)
    end
  end

  def xpath_result_string(result_ptr)
    if defined?(Leptris::XML::NATIVE_FAST)
      Leptris::XML::Native.result_string(result_ptr.address).to_s
    else
      Leptris::XML::FFI.read_owned_string(
        Leptris::XML::FFI.leptris_xpath_result_string(result_ptr))
    end
  end

  def xpath_result_free(result_ptr)
    if defined?(Leptris::XML::NATIVE_FAST)
      Leptris::XML::Native.result_free(result_ptr.address)
    else
      Leptris::XML::FFI.leptris_xpath_result_free(result_ptr)
    end
  end

  # Indexed nodeset entry -> binding wrapper (or nil). The FFI arm
  # is the portable NodeSet#[] shape: fetch the node, capture the
  # synthetic text/attribute value while the handle is alive, and
  # wrap through Node.wrap.
  def xpath_result_at(document, result_ptr, index)
    if defined?(Leptris::XML::NATIVE_FAST) && document
      Leptris::XML::Native.result_at(document, result_ptr.to_i, index)
    else
      ptr = Leptris::XML::FFI.leptris_xpath_result_get_node(result_ptr, index)
      return nil if ptr.null?

      kind = Leptris::XML::FFI.leptris_xpath_result_node_kind(result_ptr, index)
      Leptris::XML::Node.wrap(
        ptr, document,
        result_value: result_item_value(result_ptr, kind, index))
    end
  end

  # Extended serialization faces (display form, indent unit,
  # expand_empty, HTML): the native arm builds the options/ext
  # mirrors in C exactly as the FFI arm builds the FFI structs.
  def serialize_document_ext(c_ptr, indent: 0, no_decl: false,
                             encoding: nil, indent_text: false,
                             indent_unit: nil, expand_empty: false,
                             html_method: 0, indent_html: false)
    if defined?(Leptris::XML::NATIVE_FAST)
      Leptris::XML::Native.fast_document_xml_ext(
        c_ptr.address, indent.to_i, !no_decl, encoding, indent_text,
        indent_unit, expand_empty, html_method, indent_html)
    else
      serialize_document_ext_ffi(
        c_ptr, indent: indent, no_decl: no_decl, encoding: encoding,
        indent_text: indent_text, indent_unit: indent_unit,
        expand_empty: expand_empty, html_method: html_method,
        indent_html: indent_html)
    end
  end

  def serialize_element_ext(c_ptr, indent: 0, no_decl: false,
                            encoding: nil, indent_text: false,
                            indent_unit: nil, expand_empty: false,
                            html_method: 0, indent_html: false)
    if defined?(Leptris::XML::NATIVE_FAST)
      Leptris::XML::Native.fast_element_xml_ext(
        c_ptr.address, indent.to_i, !no_decl, encoding, indent_text,
        indent_unit, expand_empty, html_method, indent_html)
    else
      opts, _anchor = Leptris::XML::Serialization.build_options(
        indent: indent, no_decl: no_decl, encoding: encoding)
      ext, _unit_anchor = serialize_ext_struct(
        indent_text: indent_text, indent_unit: indent_unit,
        expand_empty: expand_empty, html_method: html_method,
        indent_html: indent_html)
      Leptris::XML::FFI.read_owned_string(
        Leptris::XML::FFI.leptris_element_serialize_ext_sized(
          c_ptr, opts.pointer, ext.pointer, ext.size))
    end
  end

  def serialize_document_html(c_ptr, indent: 0, indent_unit: nil)
    if defined?(Leptris::XML::NATIVE_FAST)
      if indent.to_i.zero? && indent_unit.nil?
        Leptris::XML::Native.fast_document_html(c_ptr.address)
      else
        Leptris::XML::Native.fast_document_xml_ext(
          c_ptr.address, indent.to_i, false, nil, false, indent_unit,
          false, 1, true)
      end
    elsif indent.to_i.zero? && indent_unit.nil?
      Leptris::XML::FFI.read_owned_string(
        Leptris::XML::FFI.leptris_document_serialize_html(c_ptr, nil))
    else
      opts, _anchor = Leptris::XML::Serialization.build_options(
        indent: indent, no_decl: true)
      ext, _unit_anchor = serialize_ext_struct(
        html_method: 1, indent_html: true, indent_unit: indent_unit)
      Leptris::XML::FFI.read_owned_string(
        Leptris::XML::FFI.leptris_document_serialize_ext_sized(
          c_ptr, opts.pointer, ext.pointer, ext.size))
    end
  end

  def serialize_element_html(c_ptr)
    if defined?(Leptris::XML::NATIVE_FAST)
      Leptris::XML::Native.fast_element_html(c_ptr.address)
    else
      ext, _unit_anchor = serialize_ext_struct(html_method: 1)
      Leptris::XML::FFI.read_owned_string(
        Leptris::XML::FFI.leptris_element_serialize_ext(
          c_ptr, nil, ext.pointer))
    end
  end

  def serialize_document_ext_ffi(c_ptr, indent:, no_decl:, encoding:,
                                 indent_text:, indent_unit:, expand_empty:,
                                 html_method:, indent_html:)
    opts, _anchor = Leptris::XML::Serialization.build_options(
      indent: indent, no_decl: no_decl, encoding: encoding)
    ext, _unit_anchor = serialize_ext_struct(
      indent_text: indent_text, indent_unit: indent_unit,
      expand_empty: expand_empty, html_method: html_method,
      indent_html: indent_html)
    Leptris::XML::FFI.read_owned_string(
      Leptris::XML::FFI.leptris_document_serialize_ext_sized(
        c_ptr, opts.pointer, ext.pointer, ext.size))
  end

  # Builds the portable ext struct; the unit anchor stays referenced
  # by the returned pair for the FFI call's duration.
  def serialize_ext_struct(indent_text: false, indent_unit: nil,
                           expand_empty: false, html_method: 0,
                           indent_html: false)
    ext = Leptris::XML::FFI::SerializeExtStruct.new
    ext[:indent_text] = indent_text ? 1 : 0
    unit_anchor = if indent_unit
                    ::FFI::MemoryPointer.from_string(indent_unit.to_s)
                  end
    ext[:indent_unit] = unit_anchor
    ext[:expand_empty] = expand_empty ? 1 : 0
    ext[:html_method] = html_method.to_i
    ext[:indent_html] = indent_html ? 1 : 0
    [ext, unit_anchor]
  end

  # Value capture for the synthetic kinds only a live result handle
  # can serve (portable fallback path).
  def result_item_value(result_ptr, kind, index)
    case kind
    when Leptris::XML::FFI::XPATH_NODE_TEXT
      Leptris::XML::FFI.leptris_xpath_result_node_value(result_ptr, index)
    when Leptris::XML::FFI::XPATH_NODE_ATTRIBUTE
      {
        name: Leptris::XML::FFI.leptris_xpath_result_node_name(
          result_ptr, index),
        value: Leptris::XML::FFI.leptris_xpath_result_node_value(
          result_ptr, index),
        owner: Leptris::XML::FFI.leptris_xpath_result_node_owner(
          result_ptr, index)
      }
    end
  end
end
