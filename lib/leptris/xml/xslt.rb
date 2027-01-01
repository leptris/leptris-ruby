# frozen_string_literal: true

require "ffi"

module Leptris::XML::XSLT
  module_function

  def parse(stylesheet_xml)
    Stylesheet.parse(stylesheet_xml)
  end

  def parse_file(path)
    Stylesheet.parse_file(path)
  end

  # A compiled XSLT 1.0 stylesheet (libleptris 1.9.1): the stylesheet
  # parses ONCE into an immutable instruction forest — patterns to
  # XPath ASTs, selects through the compiled-XPath path — then applies
  # to any number of documents with no re-parsing.
  #
  #     style = Leptris::XML::XSLT.parse(<<~XSL)
  #       <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
  #         <xsl:template match="/"><out><xsl:value-of select="count(//item)"/></out></xsl:template>
  #       </xsl:stylesheet>
  #     XSL
  #     style.apply_to(doc)      # => result Document (queryable tree)
  #     style.serialize(doc)     # => String (fragments and top-level
  #                              #    text nodes preserved)
  #
  # Transform-scoped extension functions (libleptris 1.10.37, #2686):
  # register Ruby callables on a compiled stylesheet with
  # #register_function; they are callable from transform expressions of
  # THIS stylesheet only — template select/match expressions, XPath
  # predicates, attribute value templates ({...}), xsl:value-of and
  # xsl:if/xsl:when tests, and top-level params passed to #apply_to /
  # #serialize:
  #
  #     style.register_function("urn:my", "double", 1, 1) { |n| n * 2 }
  #     style.register_function("urn:my", "keep", 1, 1) do |nodes|
  #       nodes.any? { |n| n.name == "item" }
  #     end
  #     style.serialize(doc, params: { "n" => "my:double(21)" })
  #
  class Stylesheet
    FFI_PTR_SIZE = ::FFI.type_size(:pointer)
    private_constant :FFI_PTR_SIZE

    # Thread-local stack of source documents currently being
    # transformed (mirrors the Python binding's design): callbacks
    # resolve node-set argument handles against the document of the
    # apply in flight, and concurrent transforms of one stylesheet do
    # not share this state.
    ACTIVE_DOCUMENTS_KEY = :__leptris_xslt_active_documents
    private_constant :ACTIVE_DOCUMENTS_KEY

    # GC-managed compiled handle.
    class Handle < ::FFI::AutoPointer
      def self.release(ptr)
        Leptris::XML::FFI.leptris_xslt_free(ptr)
      end
    end

    # Compile a stylesheet. Raises XPathError on a stylesheet syntax
    # error (detail on the thread-global last error).
    def self.parse(stylesheet_xml)
      raw = Leptris::XML::FFI.leptris_xslt_parse(
        stylesheet_xml.to_s, stylesheet_xml.to_s.bytesize)
      if raw.null?
        raise Leptris::XML::XPathError,
          "stylesheet parse failed: #{Leptris::XML::NativeSeam.last_error}"
      end
      new(Handle.new(raw))
    end

    # Compile from a file. Resolves §2.7 embedded stylesheets
    # (xml-stylesheet PI with an href="#id" fragment) when the file's
    # root is not itself a stylesheet.
    def self.parse_file(path)
      raw = Leptris::XML::FFI.leptris_xslt_parse_file(path.to_s)
      if raw.null?
        raise Leptris::XML::XPathError,
          "stylesheet parse failed: #{Leptris::XML::NativeSeam.last_error}"
      end
      new(Handle.new(raw))
    end

    def initialize(handle)
      @handle = handle
      # Registered callbacks, keyed by [ns_uri, local_name]. Kept
      # alive for as long as the registration exists on the engine
      # handle (the C side stores only the function pointer).
      @functions = {}
    end

    # Register a transform-scoped extension function on this compiled
    # stylesheet (libleptris 1.10.37, #2686).
    #
    # +ns_uri+ is the namespace URI the stylesheet prefix resolves to
    # (nil or "" registers an unprefixed function). +local_name+ is
    # the function's local name. +min_arity+ / +max_arity+ bound the
    # argument count; +max_arity+ = -1 means unlimited.
    #
    # The handler is +callable+ (anything responding to #call) or the
    # block, not both. It receives the XPath arguments converted to
    # Ruby values:
    #
    #   LEPTRIS_XSLT_FN_ARG_STRING   => String
    #   LEPTRIS_XSLT_FN_ARG_NUMBER   => Float
    #   LEPTRIS_XSLT_FN_ARG_BOOLEAN  => true / false
    #   LEPTRIS_XSLT_FN_ARG_NODESET  => Leptris::XML::NodeSet of nodes
    #   LEPTRIS_XSLT_FN_ARG_SEQUENCE => Array of String item values
    #   other kinds                  => String (XPath string value)
    #
    # The return value becomes the XPath result: String -> string,
    # Numeric -> number, true/false -> boolean, nil -> empty string,
    # an Array or Leptris::XML::NodeSet of nodes -> node-set, and a
    # single Node or Document -> a one-node node-set. Any other type
    # (or an exception raised by the handler) fails the transform:
    # the error is recorded on the engine's XPath error channel and
    # #apply_to / #serialize raise Leptris::XML::XPathError (the
    # message carries the Ruby exception class and message).
    #
    # The function is visible to transforms of THIS stylesheet handle
    # only (other stylesheets and plain XPath on a document do not see
    # it). It is callable from template select/match expressions,
    # predicates, attribute value templates ({...}), xsl:value-of and
    # xsl:if/xsl:when tests, and params expressions passed to
    # #apply_to / #serialize:
    #
    #     style.register_function("urn:my", "double", 1, 1) { |n| n * 2 }
    #     style.apply_to(doc, params: { "n" => "my:double(21)" })
    #
    # A prefixed call resolves the prefix through the calling
    # instruction's in-scope stylesheet namespace bindings; an
    # unprefixed call matches a nil/"" namespace registration. The
    # registration wins over a document-scoped/built-in function of
    # the same name, except unprefixed built-ins the bytecode VM
    # inlines (count, position, concat, ...) — use a namespace for
    # those. Registering the same (ns_uri, local_name) again replaces
    # the earlier handler. Callbacks must be reentrant (concurrent
    # transforms of one handle are safe).
    #
    # Returns self.
    def register_function(ns_uri, local_name, min_arity, max_arity,
                          callable = nil, &block)
      if callable && block
        raise ArgumentError, "pass either a callable or a block, not both"
      end

      handler = callable || block
      unless handler.respond_to?(:call)
        raise ArgumentError, "a callable or block is required"
      end

      uri = ns_uri.nil? ? "" : ns_uri.to_s
      name = local_name.to_s
      if name.empty?
        raise ArgumentError, "local_name must be a non-empty string"
      end

      min = validate_arity(min_arity, "min_arity")
      max = validate_arity(max_arity, "max_arity")
      if max >= 0 && max < min
        raise ArgumentError, "max_arity must be -1 or >= min_arity"
      end

      callback = ::FFI::Function.new(
        :int, [:pointer, :pointer], blocking: true
      ) do |call_ptr, _user_data|
        invoke_function(call_ptr, handler)
      end

      if @handle.nil? || @handle.null?
        raise Leptris::XML::Error, "stylesheet is closed"
      end

      status = Leptris::XML::FFI.leptris_xslt_register_function(
        @handle, uri, name, min, max, callback, nil)
      Leptris::XML::FFI.check_status(status)
      @functions[[uri, name]] = callback
      self
    end

    # Remove a registration added by #register_function. Raises
    # Leptris::XML::Error when no registration exists for the pair.
    # Returns true.
    def unregister_function(ns_uri, local_name)
      uri = ns_uri.nil? ? "" : ns_uri.to_s
      name = local_name.to_s
      if name.empty?
        raise ArgumentError, "local_name must be a non-empty string"
      end
      if @handle.nil? || @handle.null?
        raise Leptris::XML::Error, "stylesheet is closed"
      end

      status = Leptris::XML::FFI.leptris_xslt_unregister_function(
        @handle, uri, name)
      if status == Leptris::XML::FFI::LEPTRIS_ERROR_NOT_FOUND
        raise Leptris::XML::Error,
          "no extension function registered for " \
          "(#{uri.inspect}, #{name.inspect})"
      end
      Leptris::XML::FFI.check_status(status)
      @functions.delete([uri, name])
      true
    end

    # Apply to +document+ (not modified) and return the result tree
    # as an owning Document — query it with xpath/css like any other.
    #
    # params (#360, engine 1.9.288 semantics): top-level xsl:param
    # overrides as a Hash of name => value. Values evaluate as
    # XPath EXPRESSIONS — the libxslt `params` convention callers
    # know from nokogiri (whose quote_params exists to add the
    # quotes): "7 * 6" binds 42, "'7'" binds the string "7",
    # "string(/r/@v)" reads the source. A malformed expression
    # fails the transform. Absent names keep select/@default.
    # Functions registered with #register_function are callable from
    # these expressions.
    def apply_to(document, params: nil)
      raw, buffer, = with_active_document(document) do
        with_param_pairs(params) do |pairs, count|
          if pairs
            Leptris::XML::FFI.leptris_xslt_apply_params(
              @handle, document.c_ptr, pairs, count)
          else
            Leptris::XML::FFI.leptris_xslt_apply(@handle, document.c_ptr)
          end
        end
      end
      buffer&.free
      if raw.null?
        raise Leptris::XML::XPathError,
          "transform failed: #{transform_error(document)}"
      end
      Leptris::XML::Document.wrap(raw)
    end

    # Apply and serialize in one call — keeps top-level text nodes and
    # result fragments that the tree API would flatten. params: as
    # #apply_to. Raises XPathError when the transform fails (including
    # an extension-function callback failing the transform).
    def serialize(document, params: nil)
      str_ptr, buffer, = with_active_document(document) do
        with_param_pairs(params) do |pairs, count|
          if pairs
            Leptris::XML::FFI.leptris_xslt_apply_string_params(
              @handle, document.c_ptr, pairs, count)
          else
            Leptris::XML::FFI.leptris_xslt_apply_string(
              @handle, document.c_ptr)
          end
        end
      end
      buffer&.free
      if str_ptr.nil? || str_ptr.null?
        raise Leptris::XML::XPathError,
          "transform failed: #{transform_error(document)}"
      end
      Leptris::XML::FFI.read_owned_string(str_ptr)
    end

    # Flattens a params Hash into the engine's flat char** pairs
    # array (borrowed for the C call's lifetime — allocated here,
    # freed by the caller; the per-string MemoryPointers stay
    # anchored until the call returns).
    def with_param_pairs(params)
      return yield(nil, 0) if params.nil? || params.empty?
      unless params.is_a?(Hash)
        raise ArgumentError, "params must be a Hash of name => value"
      end

      entries = params.keys.map(&:to_s)
                      .zip(params.values.map { |v| v.nil? ? "" : v.to_s })
      strings = entries.flatten.map { |s| ::FFI::MemoryPointer.from_string(s) }
      buffer = ::FFI::MemoryPointer.new(:pointer, strings.size)
      strings.each_with_index do |ptr, i|
        buffer.put_pointer(i * FFI_PTR_SIZE, ptr)
      end
      [yield(buffer, entries.size), buffer, strings]
    end

    private

    def validate_arity(value, label)
      unless value.is_a?(Integer)
        raise ArgumentError, "#{label} must be an Integer"
      end
      if label == "min_arity"
        raise ArgumentError, "min_arity must be >= 0" if value.negative?
      elsif value < -1
        raise ArgumentError, "max_arity must be -1 or >= 0"
      end
      value
    end

    def transform_error(document)
      document.last_error || Leptris::XML::NativeSeam.last_error
    end

    # Push the document being transformed for the duration of the C
    # call so callbacks can wrap borrowed node handles against it.
    def with_active_document(document)
      stack = (Thread.current[ACTIVE_DOCUMENTS_KEY] ||= [])
      stack.push(document)
      yield
    ensure
      stack.pop if stack
    end

    def current_transform_document
      stack = Thread.current[ACTIVE_DOCUMENTS_KEY]
      stack&.last
    end

    # C callback entry: decode arguments, invoke the Ruby handler,
    # encode the result. Any exception / unsupported return value
    # becomes an XPath error on the engine channel; returning non-zero
    # aborts the transform.
    def invoke_function(call, handler)
      return 1 if call.nil? || call.null?
      args = decode_function_args(call)
      encode_function_result(call, handler.call(*args))
      0
    rescue Exception => e # rubocop:disable Lint/RescueException
      fail_function(call, e)
      1
    end

    def fail_function(call, error)
      message = "#{error.class}: #{error.message}"
      Leptris::XML::FFI.leptris_xslt_fn_fail(call, "FOER0000", message)
    rescue StandardError
      nil
    end

    def decode_function_args(call)
      ffi = Leptris::XML::FFI
      Array.new(ffi.leptris_xslt_fn_arg_count(call)) do |i|
        decode_function_arg(call, i)
      end
    end

    def decode_function_arg(call, index)
      ffi = Leptris::XML::FFI
      case ffi.leptris_xslt_fn_arg_kind(call, index)
      when ffi::XSLT_FN_ARG_STRING
        ffi.leptris_xslt_fn_arg_string(call, index) || ""
      when ffi::XSLT_FN_ARG_NUMBER
        out = ::FFI::MemoryPointer.new(:double)
        unless ffi.leptris_xslt_fn_arg_number(call, index, out) != 0
          raise "argument #{index}: numeric value unavailable"
        end
        out.read_double
      when ffi::XSLT_FN_ARG_BOOLEAN
        out = ::FFI::MemoryPointer.new(:int)
        unless ffi.leptris_xslt_fn_arg_boolean(call, index, out) != 0
          raise "argument #{index}: boolean value unavailable"
        end
        out.read_int != 0
      when ffi::XSLT_FN_ARG_NODESET
        decode_node_set_arg(call, index)
      when ffi::XSLT_FN_ARG_SEQUENCE
        count = ffi.leptris_xslt_fn_arg_item_count(call, index)
        Array.new(count) do |j|
          ffi.leptris_xslt_fn_arg_item_string(call, index, j) || ""
        end
      else
        ffi.leptris_xslt_fn_arg_string(call, index) || ""
      end
    end

    def decode_node_set_arg(call, index)
      ffi = Leptris::XML::FFI
      document = current_transform_document
      if document.nil?
        raise "extension function called with no active transform document"
      end

      count = ffi.leptris_xslt_fn_arg_node_count(call, index)
      nodes = []
      count.times do |i|
        ptr = ffi.leptris_xslt_fn_arg_node(call, index, i)
        next if ptr.nil? || ptr.null?
        nodes << wrap_function_node(ptr, document, call, index, count)
      end
      Leptris::XML::NodeSet.new(document, nodes)
    end

    def wrap_function_node(ptr, document, call, index, count)
      ffi = Leptris::XML::FFI
      type = Leptris::XML::NativeSeam.node_type(ptr)
      if type == ffi::NODE_ATTRIBUTE
        # Synthetic attribute nodes carry name/value in engine-private
        # storage; the public extension-function API has no per-node
        # accessor for them. Wrap as the binding's attribute wrapper,
        # recovering the value for a single-node set (the argument's
        # XPath string value equals that node's string value).
        value =
          count == 1 ? ffi.leptris_xslt_fn_arg_string(call, index) : nil
        return Leptris::XML::Node.wrap(
          ptr, document, node_type: type,
          result_value: { name: nil, value: value })
      end
      Leptris::XML::Node.wrap(ptr, document, node_type: type)
    end

    def encode_function_result(call, value)
      ffi = Leptris::XML::FFI
      case value
      when nil
        ffi.leptris_xslt_fn_return_string(call, "")
      when true, false
        ffi.leptris_xslt_fn_return_boolean(call, value ? 1 : 0)
      when String
        ffi.leptris_xslt_fn_return_string(call, value)
      when ::Numeric
        ffi.leptris_xslt_fn_return_number(call, value.to_f)
      when Array, Leptris::XML::NodeSet
        encode_node_set_result(call, value.to_a)
      when Leptris::XML::Node, Leptris::XML::Document
        encode_node_set_result(call, [value])
      else
        raise TypeError,
          "extension function returned unsupported type #{value.class}"
      end
    end

    def encode_node_set_result(call, nodes)
      ffi = Leptris::XML::FFI
      ptrs = nodes.map { |node| function_node_ref(node) }
      if ptrs.empty?
        ffi.leptris_xslt_fn_return_nodes(call, nil, 0)
        return
      end
      buffer = ::FFI::MemoryPointer.new(:pointer, ptrs.size)
      ptrs.each_with_index do |ptr, i|
        buffer.put_pointer(i * FFI_PTR_SIZE, ptr)
      end
      ffi.leptris_xslt_fn_return_nodes(call, buffer, ptrs.size)
    end

    def function_node_ref(value)
      ffi = Leptris::XML::FFI
      ptr =
        case value
        when Leptris::XML::Element
          ffi.leptris_element_as_node(value.c_ptr)
        when Leptris::XML::Node
          value.c_ptr
        when Leptris::XML::Document
          if value.freed?
            raise "extension function returned a node from a freed document"
          end
          ffi.leptris_document_node(value.c_ptr)
        else
          raise TypeError,
            "node-set members must be Leptris::XML nodes or Documents, " \
            "got #{value.class}"
        end
      if ptr.nil? || ptr.null?
        raise "extension function returned an invalid node handle"
      end
      ptr
    end
  end
end
