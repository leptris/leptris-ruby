# frozen_string_literal: true

module Leptris
  module XML
    autoload :FFI, "leptris/xml/ffi"
    autoload :NativeSeam, "leptris/xml/native_seam"
    autoload :Node, "leptris/xml/node"
    autoload :Element, "leptris/xml/element"
    autoload :Text, "leptris/xml/text"
    autoload :Comment, "leptris/xml/comment"
    autoload :CDATA, "leptris/xml/cdata"
    autoload :ProcessingInstruction, "leptris/xml/processing_instruction"
    autoload :EntityReference, "leptris/xml/entity_reference"
    autoload :Attr, "leptris/xml/attr"
    autoload :Namespace, "leptris/xml/namespace"
    autoload :Document, "leptris/xml/document"
    autoload :DocumentFragment, "leptris/xml/document_fragment"
    autoload :Builder, "leptris/xml/builder"
    autoload :DocType, "leptris/xml/doc_type"
    autoload :Declaration, "leptris/xml/declaration"
    autoload :NodeSet, "leptris/xml/node_set"
    autoload :Searchable, "leptris/xml/searchable"
    autoload :ParseOptions, "leptris/xml/parse_options"
    autoload :CssToXPath, "leptris/xml/css_to_xpath"
    autoload :CStringArray, "leptris/xml/c_string_array"
    autoload :Serialization, "leptris/xml/serialization"
    autoload :SAX, "leptris/xml/sax"
    autoload :XPath, "leptris/xml/xpath"
    autoload :EvaluationContext, "leptris/xml/evaluation_context"
    autoload :Schematron, "leptris/xml/schematron"
    autoload :Diff, "leptris/xml/diff"
    autoload :Descriptor, "leptris/xml/descriptor"
    autoload :PlanValue, "leptris/xml/plan_value"
    autoload :IterationScope, "leptris/xml/iteration_scope"
    autoload :ResultText, "leptris/xml/result_text"
    autoload :ResultAttr, "leptris/xml/result_attr"
    autoload :XSLT, "leptris/xml/xslt"
    autoload :XQuery, "leptris/xml/xquery"
    autoload :RelaxNG, "leptris/xml/relaxng"
    autoload :XSD, "leptris/xml/xsd"
    autoload :DTD, "leptris/xml/dtd"
    autoload :Pull, "leptris/xml/pull"
    autoload :Iterparse, "leptris/xml/iterparse"

    # Ractor-local cache storage (leptris-ruby Ractor audit): a
    # non-main Ractor may not read or write module/class ivars whose
    # values are not shareable, and a mutable cache hash never is.
    # Ractor#[] storage keeps one hash per Ractor (the main Ractor's
    # stays shared across its threads); engines without Ractor keep
    # the module ivar. Callers name each cache so they stay separate.
    def self.ractor_cache(name)
      if defined?(Ractor)
        Ractor.current[name] ||= {}
      else
        (@ractor_caches ||= {})[name] ||= {}
      end
    end

    # Nokogiri-style top-level entry points (Nokogiri::XML(...) /
    # Nokogiri::XML.parse). Delegates to Document.parse.
    # leptris-ruby#572: the engine's capability descriptor — the
    # raw bitset plus descriptor version (leptris/leptris#1905).
    # Frozen and memoized: the engine's answers are fixed per binary.
    # Consumers (moxml#504) OR this with wrapper knowledge; bits
    # append per the engine's contract — never reorder.
    # The memo lives in ractor_cache: a cold worker Ractor may not
    # write the module ivar (Ractor::IsolationError), and the frozen
    # hash is trivially cheap to rebuild per Ractor.
    #
    # Returns nil on the FFI-only lane (no compiled native bundle
    # for this Ruby minor, or LEPTRIS_NO_NATIVE=1): the engine's
    # struct-returning leptris_capabilities call is bridged only by
    # the native shim (libffi's small-struct value return proved
    # ABI-unreliable, #572), so without the shim the descriptor is
    # unknown. Consumers treat nil as "unknown" and fall back to
    # their own version gates (leptris-ruby#799).
    def self.capabilities
      cache = ractor_cache(:capabilities)
      return cache[:value] if cache.key?(:value)

      unless defined?(Leptris::XML::Native)
        # the native layer loads with `require "leptris"`;
        # a direct `require "leptris/xml"` has not loaded it
        # yet — the explicit entry is the parallel-API door.
        require "leptris"
      end
      unless defined?(Leptris::XML::Native)
        cache[:value] = nil
        return nil
      end

      raw = Native.capabilities
      cache[:value] = {
        caps: raw[:caps],
        descriptor_version: raw[:descriptor_version]
      }.freeze
    end

    def self.parse(xml_or_io, options: nil, readonly: false,
                   recover: true, strict: false)
      recover = false if strict
      Document.parse(xml_or_io, options: options, readonly: readonly,
                     recover: recover)
    end

    # Tree diff between two documents: equal subtrees prune in
    # O(1) by content digest; diverging regions align by LCS.
    # +ignore_ws+ treats whitespace-only text nodes as absent.
    def self.diff(document_a, document_b, ignore_ws: false)
      Leptris::XML::Diff.compute(document_a, document_b,
                                 ignore_ws: ignore_ws)
    end

    # Does +string+ contain a named entity reference that is not
    # one of the five predefined XML entities (nor numeric)? One C
    # pass (libleptris 1.9.62) — downstream adapters use it to skip
    # whole-buffer rewrites when a document is already clean.
    def self.buffer_has_nonstandard_entity?(string)
      string = string.to_s
      Leptris::XML::FFI.leptris_str_has_nonstandard_entity(
        string, string.bytesize) != 0
    end

    # Tolerant HTML parse into a standard Document (libleptris
    # 1.9.75): implied end tags, void elements, raw-text script and
    # style, lowercased names, minimized/unquoted attributes, and
    # the HTML named entities. html/head/body are synthesized; no
    # implied tbody. Malformed input degrades to text rather than
    # raising; only an entirely empty result is an error.
    #
    # MODES (libleptris 1.9.104, #659): :html4 (the default) pins
    # the libxml2/Nokogiri compatibility shape — leading
    # script/style stay in <body>, title/meta/link/base still lift
    # — so byte-parity with Nokogiri::HTML holds. :whatwg selects
    # the conformant engine: the full implied-<head> set
    # (script/style/noscript/template/... lift) and foster
    # parenting (1.9.105) — html5lib corpus 294/1555 vs Nokogiri's
    # 372; the shapes genuinely differ by spec.
    def self.parse_html(html, mode: :html4, collect_errors: false)
      html = html.to_s
      # leptris-ruby#1771: collect_errors records the §13.2.5
      # parse-error token stream as document errors (code + line +
      # column); the WHATWG engine only (the html4 compat lane
      # keeps the libxml2 posture).
      if collect_errors && mode == :whatwg
        flags = 64 # LEPTRIS_PARSE_COLLECT_HTML_ERRORS
        raw = Leptris::XML::FFI.leptris_parse_html_string_flags(
          html, html.bytesize, flags, nil)
      else
        entry =
          case mode
          when :html4 then Leptris::XML::FFI.method(:leptris_parse_html4_string)
          when :whatwg then Leptris::XML::FFI.method(:leptris_parse_html_string)
          else
            raise ArgumentError,
              "mode must be :html4 or :whatwg, got #{mode.inspect}"
          end
        raw = entry.call(html, html.bytesize, nil)
      end
      if raw.null?
        raise Leptris::XML::ParseError,
          "HTML parse failed: #{Leptris::XML::NativeSeam.last_error}"
      end
      Leptris::XML::Document.wrap(raw)
    end

    def self.parse_file(path)
      Document.parse_file(path)
    end

    class Error < StandardError; end
    class ParseError < Error; end
    # Recovered-parse diagnostics (leptris-ruby#465): nokogiri's
    # SyntaxError shape — a message plus optional position — served
    # by Document#errors.
    class SyntaxError < Error
      attr_reader :message, :line, :column, :severity, :code

      # severity: :fatal (the strict lane raises on this class) or
      # :recoverable (leptris-ruby#1749) — raise-on-fatal /
      # recover-on-recoverable without string matching.
      # code: the machine-readable token (leptris-ruby#1771 — the
      # §13.2.5 parse-error name for HTML lints, e.g.
      # "unexpected-tag-in-body"); nil when the diag has no code.
      def initialize(message, line: nil, column: nil, severity: :recoverable,
                     code: nil)
        @message = message
        @line = line
        @column = column
        @severity = severity
        @code = code
        super(message)
      end

      def fatal?
        @severity == :fatal
      end
    end
    class ReadOnlyError < Error; end
    class XPathError < Error; end
    class UseAfterFreeError < Error; end
  end
end
