# frozen_string_literal: true

module Leptris::XML::Searchable
  # Values that make a :version key the version channel (#183,
  # mirroring leptris-py#105); anything else is a namespace prefix.
  VERSION_SELECTORS = ["1.0", "3.1", :xpath10, :xpath31].freeze

  # Compiled-expression cache (TODO.perf/15): the engine caches
  # compiled strings internally, but the string path still pays
  # lookup + hashing per call — a direct handle eval measured 34%
  # under it on repeat expressions. Bounded LRU keyed on the
  # expression string; only successful compiles cache; GVL makes
  # the Hash operations safe. Version-pinned and namespace-bound
  # evaluations keep their dedicated string entries.
  COMPILED_CACHE_LIMIT = 64

  # Cache storage (Ractor): module/class ivars are off-limits to
  # non-main ractors (Ractor::IsolationError), and the compiled
  # handles are FFI pointers that can never cross a ractor boundary
  # anyway. Ractor#[] storage preserves the old sharing shape in
  # the main ractor (one cache across its threads) and gives every
  # child ractor its own (Leptris::XML.ractor_cache).
  def self.cache_store(name)
    Leptris::XML.ractor_cache(name)
  end

  def self.compiled_expression(expr)
    cache = cache_store(:compiled_expressions)
    if (hit = cache[expr])
      # The LRU refresh only matters once the bound can evict: below it
      # no entry is ever dropped, and the delete+insert pair cost a
      # measured ~170 ns on EVERY hit — on a small document that pair is
      # a visible slice of the per-query fixed cost (leptris/leptris#2497).
      # At the bound the refresh still keeps eviction recency-accurate.
      if cache.size >= COMPILED_CACHE_LIMIT
        cache.delete(expr)
        cache[expr] = hit # LRU refresh
      end
      return hit
    end
    compiled = Leptris::XML::XPath.compile(expr)
    cache.shift while cache.size >= COMPILED_CACHE_LIMIT
    cache[expr] = compiled
    compiled
  rescue Leptris::XML::XPathError
    nil # fall back to the string path — its error surface is the contract
  end

  # CSS translation cache (TODO.perf/20): the selector -> XPath
  # translation is a pure function of (selector, prefix); without
  # it every css call re-ran the regex machinery before the
  # compiled-expression cache could hit. Same bounded-LRU shape.
  def self.css_expression(selector, prefix)
    cache = cache_store(:css_expressions)
    key = "#{prefix}#{selector}"
    if (hit = cache[key])
      cache.delete(key)
      cache[key] = hit # LRU refresh
      return hit
    end
    expr = Leptris::XML::CssToXPath.convert(selector, prefix: prefix)
    cache.shift while cache.size >= COMPILED_CACHE_LIMIT
    cache[key] = expr
    expr
  end

  def xpath(*paths)
    handler, ns, version = parse_search_args(paths)
    raise ArgumentError, "custom XPath handlers not supported" if handler
    # Single-String shape (the common call): join would mint a
    # fresh String per call even for one path.
    expr = paths.one? && paths.first.is_a?(String) ? paths.first
                                                    : paths.join(" | ")

    # TODO.perf/37: the document's Pointer is lazy (materializes
    # once per document lifetime, not per parse); the ffi gem
    # does NOT convert Integers for typedef'd pointer params, so
    # the Pointer object is still what crosses here.
    doc_ptr = is_a?(Leptris::XML::Document) ? c_ptr : document.c_ptr
    context_ptr = is_a?(Leptris::XML::Document) ? nil : c_ptr

    result_ptr =
      if version
        if ns && !ns.empty?
          raise ArgumentError,
            "version: cannot be combined with namespace bindings " \
            "(the versioned engine entry takes no ns set yet)"
        end
        Leptris::XML::FFI.leptris_xpath_eval_versioned(
          doc_ptr, context_ptr, expr,
          Leptris::XML::Searchable.xpath_version_code(version), nil)
      elsif ns && !ns.empty?
        # TODO.perf/29: the compiled handle is ns-independent —
        # ride the cache and the cached ns set instead of the
        # engine's string parse per call.
        if (compiled = Leptris::XML::Searchable.compiled_expression(expr))
          Leptris::XML::FFI.with_ns_set(ns) do |set|
            compiled.eval_ns_ptrs(doc_ptr, context_ptr, set)
          end
        else
          xpath_eval_with_namespaces(doc_ptr, context_ptr, expr, ns)
        end
      elsif (compiled = Leptris::XML::Searchable.compiled_expression(expr))
        compiled.eval_ptrs(doc_ptr, context_ptr)
      else
        Leptris::XML::FFI.leptris_xpath_eval(doc_ptr, context_ptr, expr)
      end
    if result_ptr.null?
      raise Leptris::XML::XPathError,
        Leptris::XML::NativeSeam.last_error
    end

    Leptris::XML::Searchable.wrap_xpath_result(document, result_ptr)
  end

  def at_xpath(*paths)
    handler, ns, version = parse_search_args(paths)
    raise ArgumentError, "custom XPath handlers not supported" if handler
    # Single-String shape (the common call): join would mint a
    # fresh String per call even for one path.
    expr = paths.one? && paths.first.is_a?(String) ? paths.first
                                                    : paths.join(" | ")

    # TODO.perf/37: the document's Pointer is lazy (materializes
    # once per document lifetime, not per parse); the ffi gem
    # does NOT convert Integers for typedef'd pointer params, so
    # the Pointer object is still what crosses here.
    doc_ptr = is_a?(Leptris::XML::Document) ? c_ptr : document.c_ptr
    context_ptr = is_a?(Leptris::XML::Document) ? nil : c_ptr

    result_ptr =
      if version
        if ns && !ns.empty?
          raise ArgumentError,
            "version: cannot be combined with namespace bindings " \
            "(the versioned engine entry takes no ns set yet)"
        end
        Leptris::XML::FFI.leptris_xpath_eval_versioned(
          doc_ptr, context_ptr, expr,
          Leptris::XML::Searchable.xpath_version_code(version), nil)
      elsif ns && !ns.empty?
        # TODO.perf/29: the compiled handle is ns-independent —
        # ride the cache and the cached ns set instead of the
        # engine's string parse per call.
        if (compiled = Leptris::XML::Searchable.compiled_expression(expr))
          Leptris::XML::FFI.with_ns_set(ns) do |set|
            compiled.eval_ns_ptrs(doc_ptr, context_ptr, set)
          end
        else
          xpath_eval_with_namespaces(doc_ptr, context_ptr, expr, ns)
        end
      elsif (compiled = Leptris::XML::Searchable.compiled_expression(expr))
        compiled.eval_ptrs(doc_ptr, context_ptr)
      else
        Leptris::XML::FFI.leptris_xpath_eval(doc_ptr, context_ptr, expr)
      end
    if result_ptr.null?
      raise Leptris::XML::XPathError,
        Leptris::XML::NativeSeam.last_error
    end
    Leptris::XML::Searchable.wrap_xpath_first_result(document, result_ptr)
  end

  def search(*args)
    paths = args.first.is_a?(Array) ? args.first : [args.first]
    paths.map(&:to_s).all? { |p| looks_like_xpath?(p) } ? xpath(*paths) : css(*paths)
  end
  alias_method :/, :search

  # Single-node seam (round XIV): dispatch on syntax like #search,
  # then call the at_* fast paths directly — no NodeSet container,
  # no result handle, one fewer dispatch than search().first.
  def at(*args)
    # Nokogiri parity (ruby#473): at(*args) is at_xpath(*args) for
    # XPath-shaped paths — the trailing namespace-bindings hash (and
    # any other at_xpath arguments) must RIDE ALONG, not be dropped
    # (a dropped hash made namespaced lookups silently nil).
    if args.first.is_a?(Array)
      # The nokogiri array-of-paths form: unwrap the array, keep the
      # trailing arguments (bindings hash) riding along.
      at_xpath(*args.first, *args[1..])
    elsif looks_like_xpath?(args.first.to_s)
      at_xpath(*args)
    else
      at_css(*args)
    end
  end
  alias_method :%, :at

  def css(*args)
    handler, ns, version = parse_search_args(args)
    raise ArgumentError, "namespace bindings not supported in css" if ns && !ns.empty?
    raise ArgumentError, "version: is XPath-only" if version
    raise ArgumentError, "custom CSS handlers not supported" if handler
    # Nokogiri semantics: css is receiver-relative — absolute "//"
    # from a Document, descendant ".//" from elements and fragments.
    prefix = is_a?(Leptris::XML::Document) ? "//" : ".//"
    expr = args.map { |r| Leptris::XML::Searchable.css_expression(r, prefix) }
      .join(" | ")
    xpath(expr)
  end

  def at_css(*args)
    handler, ns, version = parse_search_args(args)
    raise ArgumentError, "namespace bindings not supported in css" if ns && !ns.empty?
    raise ArgumentError, "version: is XPath-only" if version
    raise ArgumentError, "custom CSS handlers not supported" if handler
    prefix = is_a?(Leptris::XML::Document) ? "//" : ".//"
    expr = args.map { |r| Leptris::XML::Searchable.css_expression(r, prefix) }
      .join(" | ")
    at_xpath(expr)
  end

  # Version-pinned evaluation (libleptris lane 15,
  # leptris_xpath_eval_versioned): :xpath10 keeps the strict XPath
  # 1.0 surface — 3.x syntax (arrow, bang, lookup, let, inline
  # functions, string templates) raises; :xpath31 evaluates the
  # full grammar (identical to #xpath's default entry). A separate
  # method by design: #xpath's trailing-hash argument is the
  # namespace-binding channel, and a declared keyword would
  # capture it.
  def xpath_versioned(expression, version)
    doc_ptr = is_a?(Leptris::XML::Document) ? c_ptr : document.c_ptr
    context_ptr = is_a?(Leptris::XML::Document) ? nil : c_ptr
    result_ptr = Leptris::XML::FFI.leptris_xpath_eval_versioned(
      doc_ptr, context_ptr, expression,
      Leptris::XML::Searchable.xpath_version_code(version), nil)
    if result_ptr.null?
      raise Leptris::XML::XPathError,
        Leptris::XML::NativeSeam.last_error
    end
    Leptris::XML::Searchable.wrap_xpath_result(document, result_ptr)
  end

  protected

  # Evaluates against a caller-owned namespace binding set; the
  # build/teardown lifecycle lives at the FFI seam (FFI.with_ns_set).
  def xpath_eval_with_namespaces(doc_ptr, context_ptr, expr, ns)
    Leptris::XML::FFI.with_ns_set(ns) do |set|
      Leptris::XML::FFI.leptris_xpath_eval_ns(doc_ptr, context_ptr, expr, set)
    end
  end


  # Version pin for xpath_versioned: :xpath10
  # keeps the strict XPath 1.0 surface (3.x syntax — arrow, bang,
  # lookup, let, inline functions — raises); :xpath31 evaluates the
  # full grammar (identical to the default entry).
  def self.xpath_version_code(version)
    case version
    when :xpath10, "1.0" then Leptris::XML::FFI::XPATH_10
    when :xpath31, "3.1" then Leptris::XML::FFI::XPATH_31
    else
      raise ArgumentError,
        "version must be :xpath10 or :xpath31, got #{version.inspect}"
    end
  end

  # Trailing-argument contract (#183): a String-keyed hash is the
  # namespace-binding channel — as is a Symbol-keyed hash (the
  # legacy prefix vocabulary, {x: "urn:x"}); a :version key whose
  # VALUE is a version selector is the version-selection channel
  # (xpath("//b", version: "1.0"), mirroring leptris-py#105). A
  # DECLARED keyword cannot carry this: the moment #xpath declares
  # one, Ruby converts the trailing namespace hash into keywords
  # (unknown keyword: "p") — so both channels stay positional and
  # dispatch on key/value here.
  # The answer for the common call shape — one String, no namespace
  # hash, no version selector, no handler. Shared and frozen: callers
  # only destructure it (the general path below answers a fresh triple
  # because `ns` there may be mutated).
  PLAIN_SEARCH_ARGS = [nil, nil, nil].freeze

  def parse_search_args(args)
    # Fast path for doc.xpath("//a/b"): the general path below mints four
    # objects (the trailing-hash scan Array, its #reverse twin, the
    # answer triple and the handler-subtraction Array) to reach
    # (nil, nil, nil) — a measured ~380 ns per call, which on a small
    # document is most of the per-query wrapper cost
    # (leptris/leptris#2497).
    return PLAIN_SEARCH_ARGS if args.size == 1 && args[0].is_a?(String)

    handler = args.find { |a| !a.is_a?(String) && !a.is_a?(Hash) && !a.is_a?(Symbol) }
    args = args - [handler] if handler
    hashes = []
    while args.last.is_a?(Hash) || args.last.nil?
      hashes << args.pop
      break if args.empty?
    end
    ns, vars = hashes.reverse
    unless vars.nil? || vars.empty?
      raise ArgumentError, "XPath variable bindings are not supported"
    end
    # Value-based disambiguation is load-bearing: Symbol keys are
    # also the namespace vocabulary, and bare keywords FUSE into a
    # preceding String-keyed hash at the call site ({"p" => uri,
    # version: "1.0"} arrives as ONE hash). A :version key with any
    # other value stays a prefix binding.
    version = nil
    if ns.is_a?(Hash)
      v = ns[:version]
      if VERSION_SELECTORS.include?(v)
        version = ns.delete(:version)
        ns = nil if ns.empty?
      elsif v.is_a?(String) && v.match?(/\A\d+\.\d+\z/)
        # A dotted-number :version value is version INTENT — raise
        # with the valid values rather than silently binding a
        # prefix literally. Genuine prefix bindings carry URIs.
        raise ArgumentError,
          "unknown XPath version #{v.inspect} " \
          "(valid: \"1.0\"/:xpath10, \"3.1\"/:xpath31)"
      end
    end
    [handler, ns, version]
  end

  def looks_like_xpath?(str)
    %r{\A(\./|/|\.\.|\.)}.match?(str)
  end

  # Single-node seam beside wrap_xpath_result: a nodeset answers
  # via result_get_node(0) + wrap + free — no NodeSet container, no
  # AutoPointer, one fewer FFI than xpath().first; scalars keep the
  # full-wrapper semantics.
  def self.wrap_xpath_first_result(document, result_ptr)
    # C seam (TODO.perf/16): nodesets materialize entry 0, free
    # the handle, and return in one dispatch. The module object
    # back means non-nodeset — the scalar path below owns it.
    if defined?(Leptris::XML::NATIVE_FAST)
      first = Leptris::XML::Native.at_xpath_first(
        document, result_ptr.address)
      return first unless first.equal?(Leptris::XML::Native)
      # Non-nodeset scalar: the shared wrap owns type + scalar read
      # (and the free) through the native seam.
      return wrap_xpath_result(document, result_ptr)
    end
    type = Leptris::XML::NativeSeam.xpath_result_type(result_ptr)
    if type == Leptris::XML::FFI::XPATH_NODESET
      ptr = Leptris::XML::FFI.leptris_xpath_result_get_node(result_ptr, 0)
      if ptr.null?
        node = nil
      else
        kind = Leptris::XML::FFI.leptris_xpath_result_node_kind(result_ptr, 0)
        node = if kind == Leptris::XML::FFI::XPATH_NODE_ATTRIBUTE
                 # moxml#679: anchor the wrapper on the owner element
                 # so a prefixed attribute resolves its namespace.
                 owner_ptr = Leptris::XML::FFI.leptris_xpath_result_node_owner(
                   result_ptr, 0)
                 parent = owner_ptr.null? ? nil : Leptris::XML::Node.wrap(owner_ptr, document)
                 Leptris::XML::ResultAttr.new(
                   ptr, document,
                   Leptris::XML::FFI.leptris_xpath_result_node_name(result_ptr, 0),
                   Leptris::XML::FFI.leptris_xpath_result_node_value(result_ptr, 0),
                   parent: parent)
               else
                 Leptris::XML::Node.wrap(ptr, document)
               end
      end
      Leptris::XML::FFI.leptris_xpath_result_free(result_ptr)
      node
    else
      wrap_xpath_result(document, result_ptr)
    end
  end

  # Shared by Searchable#xpath and Leptris::XML::XPath (compiled
  # expressions): wraps a raw XPathResult pointer into the
  # Ruby-typed result and frees the C handle.
  def self.wrap_xpath_result(document, result_ptr)
    type = Leptris::XML::NativeSeam.xpath_result_type(result_ptr)
    case type
    when Leptris::XML::FFI::XPATH_NODESET
      # leptris-ruby#775: stay LAZY. The native eager materialize
      # (TODO.perf/22) minted one wrapper per row on every xpath call,
      # so xpath(expr).size paid for the whole nodeset while moxml's
      # wrapper — on this same binding — answered from the C count.
      # NodeSet#size/length read leptris_xpath_result_count, and
      # NodeSet#each/#to_a still take the one-crossing bulk
      # materializer (TODO.perf/03), so iterate-every-row callers lose
      # nothing (measured: 410 allocations -> 11 on a 400-row count;
      # medium-doc xpath op 0.47x -> ahead of moxml).
      Leptris::XML::NodeSet.from_result(document, result_ptr)
    when Leptris::XML::FFI::XPATH_BOOLEAN
      v = Leptris::XML::NativeSeam.xpath_result_boolean(result_ptr)
      Leptris::XML::NativeSeam.xpath_result_free(result_ptr)
      v
    when Leptris::XML::FFI::XPATH_NUMBER
      v = Leptris::XML::NativeSeam.xpath_result_number(result_ptr)
      Leptris::XML::NativeSeam.xpath_result_free(result_ptr)
      v
    when Leptris::XML::FFI::XPATH_STRING
      v = Leptris::XML::NativeSeam.xpath_result_string(result_ptr)
      Leptris::XML::NativeSeam.xpath_result_free(result_ptr)
      v
    when Leptris::XML::FFI::XPATH_FUNCTION
      Leptris::XML::NativeSeam.xpath_result_free(result_ptr)
      raise Leptris::XML::XPathError,
            'XPath function items cannot cross the FFI boundary yet ' \
            '(libleptris TODO 07; call them inside the expression, ' \
            'e.g. for-each((1,2), function($n){$n+1}))'
    else
      Leptris::XML::NativeSeam.xpath_result_free(result_ptr)
      raise Leptris::XML::XPathError, "unknown xpath result type #{type}"
    end
  end
end
