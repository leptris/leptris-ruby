# frozen_string_literal: true

require "ffi"

class Leptris::XML::Document

  # @api private
  # Internal flag container shared between the Document instance and its
  # GC finalizer. Using a one-element Array because Procs close over
  # variables by reference — mutating freed[0] is visible from both
  # the explicit `free` path and the finalizer. This eliminates the
  # double-free that FFI::AutoPointer's release proc caused when
  # `Document#free` was called explicitly and then GC ran.
  Freed = Struct.new(:state)  # state: :alive | :freed

  # Mutation version: advanced by every data mutation (via
  # Node#ensure_writable!, root=, add_pi). Node memos stamp the
  # version they were computed under and recompute after any bump —
  # the invalidation that makes WRITABLE-document memoization sound.
  # Readonly documents never advance it, so their memos are forever
  # valid (ADR 0003 semantics, unchanged).
  def version
    @version
  end

  # Called by the mutation gates (Node#ensure_writable!, root=,
  # add_pi) — every memo stamped with an older version discards.
  def advance_version
    @version += 1
  end

  # True when the underlying tree is frozen — parse-created trees
  # are carved frozen, and leptris_document_freeze freezes in place.
  # Frozen nodes are never WRITTEN: mutations copy-on-write, so a
  # leaf-content memo taken under a frozen tree is eternally valid
  # (leptris-ruby#336). Memoized — freeze has no inverse; caching
  # false just keeps the version-checked path (still correct).
  def frozen_tree?
    @frozen_tree = Leptris::XML::FFI.leptris_document_is_frozen(c_ptr) == 1 if @frozen_tree.nil?
    @frozen_tree
  end

  def initialize(c_ptr = nil, freed = Freed.new(:alive))
    @c_ptr = c_ptr
    # Plain-Integer address twin of c_ptr: the native layer reads
    # this ivar directly (no method dispatch), nil'ed exactly when
    # c_ptr is.
    @c_address = c_ptr&.address
    @freed = freed
    @readonly = false
    @version = 0
    # Per-document STRONG cache for Node wrappers, keyed on c_ptr
    # address. Every wrapper is created through Node.wrap, which is the
    # single construction path, so the same C node always yields the
    # same Ruby object. Cleared when the Document is freed — no stale
    # entries.
    #
    # Deliberately NOT ObjectSpace::WeakMap: a weak cache makes wrapper
    # identity a GC race. `doc.root.equal?(doc.root)` failed on the
    # Windows CI matrix (188 examples, the 4 identity specs) because
    # between the two calls the first wrapper was referenced only by
    # the weak map — any GC sweep evicted it and the second call built
    # a fresh object. A strong cache costs at most one wrapper per node
    # actually visited, held until the document dies.
    #
    # Allocated lazily: parse-heavy loops stop paying one Hash per
    # document for trees that are freed before any wrap.
  end

  # TODO.perf/37: the Integer address is canonical; the Pointer
  # materializes only when read (parse/create faces skip it).
  # A freed document answers nil — never re-materialize a stale
  # or absent address.
  def c_ptr
    @c_ptr ||= (@c_address && ::FFI::Pointer.new(@c_address))
  end

  # The Integer twin of #c_ptr.
  def c_address
    @c_address
  end

  def wrapper_cache
    @wrapper_cache ||= {}
  end

  # #231: deterministic scope — yields the document, guarantees
  # teardown at block exit (even on raise). Frameworks with their
  # own finalizer timing worries can wrap every parse in this and
  # skip the GC-via-finalizer slot entirely.
  def self.open(xml_or_io, **kwargs)
    doc = parse(xml_or_io, **kwargs)
    return doc unless block_given?
    begin
      yield doc
    ensure
      doc.free
    end
  end

  # #230: bulk hydration walks — one C pass per subtree, no per-node
  # Ruby wrapper construction. snapshot returns an Array of rows
  # (consumer iterates and builds typed objects in one pass);
  # walk_subtree yields rows through a block (lower peak memory for
  # very large subtrees).
  def snapshot(node)
    if defined?(Leptris::XML::NATIVE_FAST)
      Leptris::XML::Native.snapshot_subtree(
        self, node.respond_to?(:c_address) ? node.c_address : nil)
    else
      rows = []
      walk_subtree(node) { |row| rows << row }
      rows
    end
  end

  def walk_subtree(node, &block)
    return enum_for(:walk_subtree, node) unless block
    if defined?(Leptris::XML::NATIVE_FAST)
      # The public cursor yields the same C-materialized rows as
      # #snapshot. The C cursor prototype was deliberately not
      # exposed: a Proc-calling recursive C walk crashed under
      # MRI; snapshot is the safe one-pass bulk surface.
      snapshot(node).each(&block)
      return
    end
    # FFI fallback: recursive walk (the historical per-node shape).
    if node.is_a?(Leptris::XML::Node)
      yield(element_row(node)) if node.element?
      node.element_children.each { |c| walk_subtree(c, &block) }
    end
  end

  def element_row(el)
    { kind: "element", name: el.name, prefix: el.namespace&.prefix,
      uri: el.namespace&.href, attrs: el.attributes,
      text: el.element_children.find { |c| c.text? }&.content,
      depth: 0 }
  end

  # Nokogiri parity (ruby#465): parse() RECOVERS malformed input by
  # default — a best-effort tree plus doc.errors, never a raise.
  # Pass `strict: true` (or rescue ParseError) for the historical
  # raise-on-malformed behavior.
  #
  # ruby#697: recover is the FALLBACK, not the lane. Every parse rides
  # the strict native fast path FIRST; only when that parse fails does
  # a recover: true parse re-run the input through the error-tolerant
  # lane (the pre-#697 default). Well-formed input — the overwhelmingly
  # common case — builds the identical DOM under both lanes
  # (spec/xml/recover_fast_path_spec.rb pins the equivalence), so the
  # semantics are unchanged and the fast path is reachable by default
  # again (~1.5x on serialbench medium). The double parse lands only
  # on malformed input, which is already an error path.
  def self.parse(xml_or_io, options: nil, readonly: false,
                 recover: true, strict: false, strict_wf: false)
    recover = false if strict
    xml = xml_or_io.is_a?(String) ? xml_or_io : xml_or_io.read
    if xml.empty?
      raise Leptris::XML::ParseError, "empty input"
    end
    # Fast lane (#2604): a strict parse with no options — the shape
    # every small-document benchmark and most strict callers use —
    # reaches the native parse + wrapper in one dispatch, skipping the
    # options normalization, the parse_strict seam and the readonly
    # tap block. Same error contract as the general path. The strict-WF
    # flag (leptris#2607) rides the flags path below, never this lane.
    if options.nil? && !recover && !strict_wf &&
        defined?(Leptris::XML::NATIVE_FAST)
      doc = Leptris::XML::Native.parse_binding_document(xml)
      if doc.nil?
        raise Leptris::XML::ParseError,
              "leptris_parse_string failed: " +
              Leptris::XML::NativeSeam.last_error
      end
      doc.readonly! if readonly
      return doc
    end
    # The default path (no options) allocates nothing: ParseOptions.new
    # here would only discover flags==0 (#187 — per-call overhead is
    # most of a small-document parse). A given options object is
    # normalized exactly as before: recover: true merges into it, and
    # its own recover? flag stays authoritative (recover: false passed
    # alongside a recovering options object still recovers).
    if options.nil?
      flags = strict_wf ? Leptris::XML::ParseOptions::STRICT_WF : 0
      recovering = recover
    else
      unless options.is_a?(Leptris::XML::ParseOptions)
        raise ArgumentError, "options must be a Leptris::XML::ParseOptions"
      end
      options = options | Leptris::XML::ParseOptions.new(recover: true) if
        recover && !options.recover?
      flags = options.flags
      flags |= Leptris::XML::ParseOptions::STRICT_WF if strict_wf
      recovering = options.recover?
    end
    # Strict XML/Namespaces validation (leptris#2607) is a verdict, not
    # a best-effort fallback: a violation raises ParseError and never
    # reaches the recover lane, whether it was asked for by keyword or
    # by a ParseOptions carrying the STRICT_WF flag.
    strict_wf ||= (flags & Leptris::XML::ParseOptions::STRICT_WF) != 0
    doc = parse_strict(xml, flags)
    if doc.nil?
      if recovering && !strict_wf
        doc = parse_recovering(xml, options)
      else
        raise Leptris::XML::ParseError,
              "leptris_parse_string failed: " +
              Leptris::XML::NativeSeam.last_error
      end
    end
    doc.readonly! if readonly
    doc
  end

  # The strict lane: leptris_parse_string (flags == 0) or
  # leptris_parse_string_flags, through the native face when the
  # compiled layer is loaded. Returns the wrapped document, or nil when
  # the parse fails (the failure detail is in the thread-local
  # leptris_last_error). Never raises.
  def self.parse_strict(xml, flags)
    if defined?(Leptris::XML::NATIVE_FAST) && flags.zero?
      # TODO.perf/35: parse + wrapper + lifetime handle in one C
      # dispatch.
      return Leptris::XML::Native.parse_binding_document(xml)
    end
    raw =
      if flags.zero?
        Leptris::XML::FFI.leptris_parse_string(xml, xml.bytesize, nil)
      else
        Leptris::XML::FFI.leptris_parse_string_flags(
          xml, xml.bytesize, flags, nil)
      end
    raw.null? ? nil : wrap(raw)
  end

  # The recover lane (ruby#697 fallback; ruby#465 semantics): the
  # options-struct entry is the only carrier — recover is a struct
  # field, not a parse flag. +options+ carries the caller's flags (nil
  # = the default lane). Always rides FFI: the struct's strict_mode /
  # max_depth are -1 / 0 (keep the thread defaults) where the native
  # face's recover branch pins strict_mode, and this path runs only
  # after a parse already failed — there is no hot path to protect.
  # The engine answers an empty document rather than NULL under
  # recover; a NULL here means that contract changed — fail loudly.
  def self.parse_recovering(xml, options)
    options ||= Leptris::XML::ParseOptions.new(recover: true)
    options = options | Leptris::XML::ParseOptions.new(recover: true) unless
      options.recover?
    # The status out-param is nullable; the thread-local last error
    # carries failure detail, and skipping the per-parse MemoryPointer
    # is measurable on small documents.
    raw = Leptris::XML::FFI.leptris_parse_string_ex(
      xml, xml.bytesize, options.to_c_struct.pointer, nil)
    if raw.null?
      # Unreachable in practice: recover returns an empty document
      # rather than NULL; kept so a contract change fails loudly.
      raise Leptris::XML::Error,
            "leptris_parse_string_ex returned NULL under recover"
    end
    wrap(raw)
  end
  private_class_method :parse_strict, :parse_recovering

  def self.parse_file(path, readonly: false)
    raw = Leptris::XML::FFI.leptris_parse_file(path, nil)
    if raw.null?
      raise Leptris::XML::ParseError,
        "leptris_parse_file failed: " +
        Leptris::XML::NativeSeam.last_error
    end
    wrap(raw).tap { |doc| doc.readonly! if readonly }
  end

  # Create an empty document (no root element) backed by its own memory
  # pool. Elements for the tree are created against it via
  # #create_element and friends, then attached with #root=.
  def self.create
    # One C dispatch (TODO.perf/12): engine create + wrapper
    # (ivar-seeded) + lifetime handle. The FFI+wrap shape stays
    # for LEPTRIS_NO_NATIVE.
    if defined?(Leptris::XML::NATIVE_FAST)
      doc = Leptris::XML::Native.create_binding_document
      raise Leptris::XML::Error,
        "leptris_document_create failed" if doc.nil?
      return doc
    end
    raw = Leptris::XML::FFI.leptris_document_create
    raise Leptris::XML::Error,
      "leptris_document_create failed" if raw.null?
    wrap(raw)
  end

  # Markup-accumulating construction (#374 lever 2): the block
  # accumulates well-formed markup in Ruby; the flush performs
  # ONE native crossing for the whole subtree. Exactly one root
  # element — the parsed root is adopted with set_root_ex.
  # Returns the flush's value (the installed root element).
  #
  #     doc = Leptris::XML::Document.create
  #     doc.build { |b| b.catalog(id: "c") { b.item { b.name "x" } } }
  def build
    builder = Leptris::XML::Builder.new(self)
    yield builder
    builder.flush
  end

  # Deep copy of +node+ in a NEW document — the one authority
  # behind Node#dup / Element#dup and the indent-unit path.
  # Elements deep-copy through the C copier (every child kind and
  # namespace survives, #696/#721/#812); every other node kind
  # rebuilds by value through this document's factories — their
  # entire state is the payload the factory takes (#161). The
  # returned node is detached from the original and fully usable.
  def self.copy_of(node)
    new_doc = create
    return rebuild_node(node, new_doc) unless node.element?
    copy = Leptris::XML::FFI.leptris_element_copy(node.c_ptr, new_doc.c_ptr)
    raise Leptris::XML::Error, "leptris_element_copy failed" if copy.null?
    new_doc.root = Leptris::XML::Node.wrap(copy, new_doc)
  end

  def self.rebuild_node(node, new_doc)
    case node.type
    when Leptris::XML::FFI::NODE_TEXT
      new_doc.create_text_node(node.content)
    when Leptris::XML::FFI::NODE_CDATA
      new_doc.create_cdata(node.content)
    when Leptris::XML::FFI::NODE_COMMENT
      new_doc.create_comment(node.content)
    when Leptris::XML::FFI::NODE_PI
      new_doc.create_processing_instruction(node.name, node.content)
    else
      raise Leptris::XML::Error,
        "dup is not supported for #{node.class} nodes"
    end
  end
  private_class_method :rebuild_node

  # Convert a raw LeptrisDocument pointer into a Ruby Document with safe
  # GC lifetime management. The finalizer captures the raw address
  # integer (not the Document or Pointer object — those would prevent
  # GC) and shares a one-shot flag with the instance so explicit
  # `#free` and the GC finalizer can never both call
  # `leptris_document_free` on the same address.
  def self.wrap(raw_address)
    addr = raw_address.is_a?(::FFI::Pointer) ? raw_address.address : raw_address
    ptr = ::FFI::Pointer.new(addr)
    freed = Freed.new(:alive)
    doc = new(ptr, freed)
    if defined?(Leptris::XML::NATIVE_FAST)
      # TypedData dfree owns the release at GC (TODO.perf/12): no
      # Ruby finalizer, no FFI dispatch from finalizer context.
      # Freed stays the shared free-state for #freed?/#free.
      Leptris::XML::Native.doc_handle_attach(doc)
    else
      ObjectSpace.define_finalizer(doc, finalizer(addr, freed))
    end
    doc
  end

  def self.finalizer(address, freed)
    proc do
      next if freed.state == :freed
      freed.state = :freed
      ptr = ::FFI::Pointer.new(address)
      # leptris-ruby#784: bounded absorb retention — a copy-donor
      # source's link is released first (refused while borrowed).
      if defined?(Leptris::XML::FFI) &&
         Leptris::XML::FFI.respond_to?(:leptris_document_unabsorb)
        Leptris::XML::FFI.leptris_document_unabsorb(ptr)
      end
      Leptris::XML::FFI.leptris_document_free(ptr)
    end
  end
  private_class_method :finalizer

  # leptris-ruby#784: an absorbed source that borrowed nothing (no
  # node of its pool is reachable from the absorber's tree) releases
  # its absorb link before the free, so the free is the REAL release
  # instead of staying anchored for the absorber's life. The engine
  # refuses while any moved node remains — the #1548 move guarantee.
  # Engines without the face keep the absorb lifetime unchanged.
  def release_absorb_link(ptr)
    return unless Leptris::XML::FFI.respond_to?(:leptris_document_unabsorb)

    Leptris::XML::FFI.leptris_document_unabsorb(ptr)
  rescue StandardError
    nil
  end
  private :release_absorb_link

  def root
    raise Leptris::XML::UseAfterFreeError if @freed.state == :freed
    return nil if @c_address.nil?
    # Version-stamped memo (TODO.perf/13): root changes only
    # through mutations that advance @version (root=, unlink) or
    # #free (which nils c_ptr above) — the entry point of every
    # pipeline stops paying FFI + wrap per call.
    return @root if @root_version == @version
    result = Leptris::XML::NativeSeam.document_root(self)
    @root = result
    @root_version = @version
    result
  end

  # The document node — navigation head over the whole tree chain
  # [prolog comments/PIs, root element, epilog comments/PIs] in
  # document order (libleptris 1.9.7, upstream #580: the libxml2
  # model; XPath /comment() and //processing-instruction() see the
  # document-level nodes). A stable, document-owned singleton —
  # Node.wrap's cache keeps the returned wrapper identical.
  def node
    raise Leptris::XML::UseAfterFreeError if @freed.state == :freed
    @node ||= Leptris::XML::Node.wrap(
      Leptris::XML::FFI.leptris_document_node(c_ptr), self)
  end

  # The document's children, via the document node: prolog
  # comments/PIs, the root element, epilog comments/PIs, in
  # document order (Nokogiri-parity shape).
  #
  # On programmatically built documents the C document node's chain
  # misses a root attached via #root= until some other document
  # mutation refreshes it (leptris-ruby#91 — libleptris's
  # document_set_root does not register into the chain). The merge
  # below splices the attached root in by document order whenever
  # the chain lacks it, so parsed and built documents read the
  # same. Prolog/epilog placement uses node_compare against the
  # root.
  # The declaration (leptris-ruby#459) rides in FRONT of the C child
  # chain — it is document state, not a chain node, so the C-facing
  # child logic below never sees it.
  def children
    base = document_child_nodes
    return base if declaration.nil?
    # .dup: NodeSet#to_a hands back the LIVE memoized array — unshifting
    # into it would inject the Declaration into the underlying child
    # list and poison every later children call (leptris#1732 class).
    list = base.to_a.dup
    list.unshift(declaration)
    Leptris::XML::NodeSet.new(self, list)
  end

  def document_child_nodes
    doc_node = node
    return Leptris::XML::NodeSet.new(self, []) if doc_node.nil?
    kids = doc_node.children.to_a
    root_ptr = Leptris::XML::FFI.leptris_document_root(c_ptr)
    return kids if root_ptr.null?
    return kids if kids.any? { |child| child.c_ptr == root_ptr }
    root = Leptris::XML::Node.wrap(root_ptr, self)
    # A replaced root stays in the C chain until another document
    # mutation refreshes it — the chain's element slots other than
    # the current root are stale old roots. The new root inherits
    # the first stale slot's position (the prolog/epilog split
    # follows where the old root sat); with no stale element
    # (programmatically built documents) placement falls back to
    # document-order comparison.
    stale = kids.select do |child|
      child.element? && child.c_ptr != root_ptr
    end
    if stale.any?
      kept = kids.reject { |child| stale.include?(child) }
      slot = kids.index(stale.first)
      kept.insert(slot, root)
      Leptris::XML::NodeSet.new(self, kept)
    else
      prolog, epilog = kids.partition do |child|
        Leptris::XML::FFI.leptris_node_compare(child.c_ptr, root_ptr).negative?
      end
      Leptris::XML::NodeSet.new(self, prolog + [root] + epilog)
    end
  end

  # Attach +element+ as the document's root element. The element must
  # have been created against this document and must not already have
  # a parent. Any previous root is left detached (still owned by the
  # document's pool until #free).
  def root=(element)
    raise Leptris::XML::UseAfterFreeError if @freed.state == :freed
    # Same mutation gate as every other writer — the FFI path
    # historically missed it (TODO.perf/33: the C face exposed
    # the divergence; readonly is one-way, so one ivar read).
    if @readonly
      raise Leptris::XML::ReadOnlyError,
            "document is readonly — root= attempted"
    end
    # A document root has no in-scope declarations of its own —
    # lift everything the element's source scope carried (#178).
    unless Leptris::XML::Element.skip_adoption_lift?(element)
      Leptris::XML::Element.lift_namespaces_for_adoption(element, {})
    end
    # TODO.perf/33: gates + bump + engine set_root in one C
    # dispatch (the FFI call plus the c_ptr materialization fed
    # ~5% of a fresh-doc build).
    # Cross-document adoption (1.9.292, #371): the engine DEEP-COPIES
    # the foreign subtree into this document's pool and reports the
    # installed element — a fresh handle distinct from the source
    # pointer. Same-document installs keep the native fast path.
    # Docless roots count as foreign (#376): a plain set_root of a
    # foreign-pool node links the pointer WITHOUT adopting it into
    # this pool — writes through this document land in the source
    # arena and reads through the root memo miss them. The ex-face
    # copies properly.
    cross = Leptris::XML::Element.foreign_to?(element, self)
    installed_ptr = nil
    if cross
      out = ::FFI::MemoryPointer.new(:pointer)
      Leptris::XML::FFI.check_status(
        Leptris::XML::FFI.leptris_document_set_root_ex(
          c_ptr, element.c_ptr, out))
      installed_ptr = out.read_pointer
      @version += 1
    elsif defined?(Leptris::XML::NATIVE_FAST)
      Leptris::XML::Native.set_binding_root(self, element.c_address)
    else
      Leptris::XML::FFI.check_status(
        Leptris::XML::FFI.leptris_document_set_root(c_ptr, element.c_ptr))
      @version += 1
    end
    if cross
      # Re-home the caller's wrapper onto the installed root (#784):
      # the engine deep-copies the foreign root into THIS pool and
      # reports the copy through set_root_ex — the source original
      # is no longer the caller's node. #document/#parent answer
      # this document and the address is the installed copy.
      Leptris::XML::Node.invalidate_cross_document!(element, self)
      unless installed_ptr.nil? || installed_ptr.null?
        Leptris::XML::Node.rebase_installed!(
          element, installed_ptr.address, self)
      end
    end
    # Seed the root memo through wrap: a cross-document element
    # must enter THIS document's identity cache with @document
    # pointing here, not ride its source-document wrapper.
    @root = Leptris::XML::Node.wrap(installed_ptr || element.c_ptr, self)
    @root_version = @version
    element
  end

  # attributes: optional Hash of {name => value} applied in the
  # SAME engine crossing as construction
  # (leptris_element_new_with_attributes, #1344) — builder paths
  # collapse from 1 + N crossings to one. nil values store the
  # empty string; duplicate names replace, last wins (engine
  # semantics, identical to per-pair set_attribute).
  def create_element(name, attributes = nil)
    # TODO.perf/09: one C call creates + wraps when the ext is
    # loaded — no FFI marshaling, no wrap_fresh frames.
    if defined?(Leptris::XML::NATIVE_FAST)
      node = Leptris::XML::Native.create_binding_element(
        self, name.to_s, attributes)
      raise Leptris::XML::Error, "leptris_element_create failed" if node.nil?
      return node
    end
    ptr =
      if attributes && !attributes.empty?
        names = attributes.map { |k, _| k.to_s }
        values = attributes.map { |_, v| v.nil? ? "" : v.to_s }
        nb, na = Leptris::XML::CStringArray.to_c(names)
        vb, va = Leptris::XML::CStringArray.to_c(values)
        Leptris::XML::FFI.leptris_element_new_with_attributes(
          c_ptr, name.to_s, nb, vb, names.size)
      else
        Leptris::XML::FFI.leptris_element_create(c_ptr, name)
      end
    raise Leptris::XML::Error, "leptris_element_create failed" if ptr.null?
    Leptris::XML::Node.wrap_fresh(ptr, self, Leptris::XML::FFI::NODE_ELEMENT)
  end

  def create_text_node(content)
    if defined?(Leptris::XML::NATIVE_FAST)
      node = Leptris::XML::Native.create_binding_text(self, content.to_s)
      raise Leptris::XML::Error, "leptris_text_node_create failed" if node.nil?
      return node
    end
    ptr = Leptris::XML::FFI.leptris_text_node_create(c_ptr, content.to_s)
    raise Leptris::XML::Error, "leptris_text_node_create failed" if ptr.null?
    Leptris::XML::Node.wrap_fresh(ptr, self, Leptris::XML::FFI::NODE_TEXT)
  end

  def create_comment(content)
    ptr = Leptris::XML::FFI.leptris_comment_node_create(c_ptr, content.to_s)
    raise Leptris::XML::Error, "leptris_comment_node_create failed" if ptr.null?
    Leptris::XML::Node.wrap_fresh(ptr, self, Leptris::XML::FFI::NODE_COMMENT)
  end

  def create_cdata(content)
    ptr = Leptris::XML::FFI.leptris_cdata_node_create(c_ptr, content.to_s)
    raise Leptris::XML::Error, "leptris_cdata_node_create failed" if ptr.null?
    Leptris::XML::Node.wrap_fresh(ptr, self, Leptris::XML::FFI::NODE_CDATA)
  end

  def create_processing_instruction(target, data = "")
    ptr = Leptris::XML::FFI.leptris_pi_node_create(c_ptr, target.to_s, data.to_s)
    raise Leptris::XML::Error, "leptris_pi_node_create failed" if ptr.null?
    Leptris::XML::Node.wrap_fresh(ptr, self, Leptris::XML::FFI::NODE_PI)
  end

  def fragment(markup)
    Leptris::XML::DocumentFragment.parse(markup, self)
  end


  # XInclude with the 1.9.357 resolver policy (#1694), through
  # leptris_xinclude_process_opts: base_url seeds the xml:base chain,
  # catalog_path maps URIs via an XML Catalog, and no_network (the
  # default) refuses remote schemes with a resource error so
  # xi:fallback applies. The Ruby resolver hook is not exposed yet —
  # the C resolver pointer stays NULL (file loader only).
  def process_xinclude(base_url: nil, catalog_path: nil,
                       no_network: true)
    opts = Leptris::XML::FFI::XIncludeOpts.new
    opts[:resolver] = ::FFI::Pointer::NULL
    opts[:resolver_user] = ::FFI::Pointer::NULL
    if catalog_path
      cp = ::FFI::MemoryPointer.from_string(catalog_path.to_s)
      opts[:catalog_path] = cp
    else
      opts[:catalog_path] = ::FFI::Pointer::NULL
    end
    opts[:no_network] = no_network ? 1 : 0
    Leptris::XML::FFI.check_status(
      Leptris::XML::FFI.leptris_xinclude_process_opts(
        c_ptr, base_url, opts))
    @version += 1
    self
  ensure
    cp&.free
  end

  def dup
    raw = Leptris::XML::FFI.leptris_document_copy(c_ptr)
    raise Leptris::XML::Error, "leptris_document_copy failed" if raw.null?
    self.class.wrap(raw)
  end
  alias_method :clone, :dup

  def doctype
    ptr = Leptris::XML::FFI.leptris_document_internal_subset(c_ptr)
    return nil if ptr.null?
    wrap_doctype(ptr)
  end
  alias_method :internal_subset, :doctype

  # One DocType wrapper per C node per document (leptris-ruby#459):
  # the attach routes and the readers hand back the SAME Ruby object
  # the consumer created or received before.
  def wrap_doctype(ptr)
    @doctype_wrappers ||= {}
    @doctype_wrappers[ptr.address] ||= Leptris::XML::DocType.new(ptr, self)
  end

  # indent_text selects the ext-serializer knob (libleptris 1.9.22):
  # a STRING is the indent unit with Nokogiri's semantics — the unit
  # replaces the default spaces, one copy per depth level, standard
  # layout (requires indent > 0); true selects the display form
  # (1.9.9 #129 — text and mixed content indent too; output is
  # display-oriented and not round-trip-guaranteed).
  def to_xml(indent: 0, no_decl: false, encoding: nil, indent_text: false)
    raise Leptris::XML::UseAfterFreeError if @freed.state == :freed
    # Native lane straight from the address: skips the Method-name
    # discrimination in Serialization.to_xml and the FFI::Pointer
    # mint (~0.3us on a small-document serialize). indent_text shapes
    # and the FFI fallback keep the general path below.
    if indent_text == false && @c_address &&
       defined?(Leptris::XML::NATIVE_FAST)
      # Straight to the native face (#2604): the Serialization.document_xml
      # forward costs a call + kwargs hash per serialize on this lane
      # (Serialization.document_xml stays for direct callers).
      return Leptris::XML::Native.fast_document_xml(
        @c_address, indent.to_i, !no_decl, encoding)
    end
    return "" if c_ptr.nil?
    case indent_text
    when String
      return Leptris::XML::Serialization.to_xml_indent_unit(
        c_ptr, indent_text, indent: indent, no_decl: no_decl,
        encoding: encoding)
    when true
      return Leptris::XML::Serialization.to_xml_display(
        c_ptr, indent: indent, no_decl: no_decl, encoding: encoding)
    end
    Leptris::XML::Serialization.to_xml(
      Leptris::XML::Serialization.document_serialize_into, c_ptr,
      indent: indent, no_decl: no_decl, encoding: encoding)
  end

  # Nokogiri parity (leptris#1595): to_s serializes the document.
  def to_s
    to_xml
  end
  alias_method :to_s, :to_xml
  alias_method :serialize, :to_xml

  # HTML5 serialization (#309): void elements without a trailing
  # slash (`<br>`), script/style content as raw text, text/attr
  # entity escaping per HTML rules, the DOCTYPE emitted first.
  # Walks the tree in Ruby — the engine-side serialization mode is
  # the perf headroom this face gates on.
  def to_html(indent: 0, indent_text: nil)
    raise Leptris::XML::UseAfterFreeError if @freed.state == :freed
    Leptris::XML::Serialization.document_html(
      c_ptr, indent: indent, indent_text: indent_text)
  end

  def save(path, mode: :xml, **opts)
    opts_struct, _encoding_anchor = Leptris::XML::Serialization.build_options(
      indent: opts.fetch(:indent, 0),
      no_decl: opts.fetch(:no_decl, false),
      encoding: opts[:encoding])
    status =
      if mode == :html
        Leptris::XML::FFI.leptris_document_save_html(
          c_ptr, path, opts_struct.pointer)
      elsif mode != :xml
        raise ArgumentError, "mode must be :xml or :html, got #{mode.inspect}"
      else
        Leptris::XML::FFI.leptris_document_save_file(
          c_ptr, path, opts_struct.pointer)
      end
    Leptris::XML::FFI.check_status(status)
    self
  end

  def canonicalize(version = Leptris::XML::FFI::C14N_1_0,
                   inclusive_namespaces = nil,
                   with_comments: false,
                   exclusive: false,
                   mode: nil)
    raise Leptris::XML::UseAfterFreeError if @freed.state == :freed
    return "" if c_ptr.nil?
    resolved_mode = mode || (exclusive ? Leptris::XML::FFI::C14N_MODE_EXCLUSIVE
                                       : Leptris::XML::FFI::C14N_MODE_CANONICAL)
    Leptris::XML::Serialization.canonicalize(
      Leptris::XML::FFI.method(:leptris_c14n_canonicalize_ex), c_ptr,
      version: version, mode: resolved_mode,
      inclusive_namespaces: inclusive_namespaces,
      with_comments: with_comments)
  end
  alias_method :c14n, :canonicalize

  # Move semantics for doomed splice sources (1.9.311, engine
  # #1548): transfer +other+'s pool ownership into this document
  # in one call. Every subsequent cross-document splice of other's
  # nodes into THIS document moves by reference — O(1), no deep
  # copy, no live-set doubling (the sectioned-cleanup flow's 7GB
  # cg3 overrun). other's #free releases only its handle while this
  # document lives; this document's free then performs the real
  # release, and a source that outlives it (engine #1557) performs
  # the release itself. Chaining rejects (an absorbed document
  # cannot absorb or be absorbed again). Returns self.
  #
  # Retention is bounded (#784): the anchor keeps +other+'s pool ONLY
  # while a node moved out of it (by reference) lives in this tree.
  # A source that only ever donated copies — nothing of its pool is
  # reachable here — is released when its own Document is dropped
  # (engine leptris_document_unabsorb, refused while borrowed).
  def absorb(other)
    raise Leptris::XML::UseAfterFreeError if @freed.state == :freed
    unless other.is_a?(Leptris::XML::Document)
      raise ArgumentError, "absorb expects a Leptris::XML::Document"
    end

    Leptris::XML::FFI.check_status(
      Leptris::XML::FFI.leptris_document_absorb(c_ptr, other.c_ptr))
    other.mark_absorbed_into(self)
    self
  end

  # Absorption bookkeeping (private seam — never set ivars across
  # objects by hand): splice seams skip source-side removals because
  # absorbed splices MOVE the node (nothing to remove). The release
  # paths need no flag — leptris_document_free reads the absorption
  # state itself (engine #1557).
  def mark_absorbed_into(destination)
    @absorbed_into = destination
  end

  def absorbed_into?(destination)
    @absorbed_into&.equal?(destination)
  end

  def absorbed?
    !@absorbed_into.nil?
  end

  # leptris#1866 / leptris-ruby#784: lifetime anchor for a BORROWED
  # source — an absorbed source whose splice moved nodes by reference
  # (engine #1548), so its pool now backs part of this tree. The
  # target keeps the source handle so no wrapper/cache can outlive
  # the source arena. A copy-donor source is NEVER retained: the
  # #1528 cross-document splice adopts BY COPY into this pool, so
  # nothing here borrows its pool and the caller may drop it.
  def retain_source_document!(source)
    return unless source.is_a?(Leptris::XML::Document)
    return if source.equal?(self)
    (@retained_sources ||= []) << source
    source
  end

  def free
    return if @freed.state == :freed
    @freed.state = :freed
    # An absorbed source's pool belongs to its absorber: for it this
    # call drops the handle, or — once the absorber died first — is
    # the real release the engine deferred to it. #784: a source
    # that only ever donated copies has its absorb link released
    # first, so this call IS the real release (bounded retention).
    # Native lane: unabsorb + free + lifetime-handle detach in one
    # direct-ABI dispatch; FFI lane: the portable release block.
    Leptris::XML::NativeSeam.release_document(self) do
      unless c_ptr.nil?
        ptr = c_ptr
        release_absorb_link(ptr)
        Leptris::XML::FFI.leptris_document_free(ptr)
      end
    end
    @c_ptr = nil
    @c_address = nil
    @wrapper_cache&.clear
    # ruby#587: release the native identity cache at free time —
    # the wrapper set dies with the document, not at GC time.
    @native_cache = nil
  end

  # Enable the first-party EXSLT-style extension pack on this
  # document: str:/set:/math: prefixed functions (replace, tokenize,
  # split, concat, padding; distinct, intersection, difference,
  # leading, trailing; max, min, abs, sqrt, power) as native C
  # handlers. Returns self for chaining.
  def exslt
    Leptris::XML::FFI.check_status(
      Leptris::XML::FFI.leptris_exslt_enable(c_ptr))
    self
  end

  # Document-level processing instructions (not tree nodes):
  # an array of [target, data] pairs in document order.
  def processing_instructions
    return @processing_instructions if @pi_version == @version
    count = Leptris::XML::FFI.leptris_document_pi_count(c_ptr)
    result = count.times.map do |i|
      [Leptris::XML::FFI.leptris_document_pi_target(c_ptr, i),
       Leptris::XML::FFI.read_pi_data(
         Leptris::XML::FFI.leptris_document_pi_data(c_ptr, i)).to_s]
    end
    @processing_instructions = result
    @pi_version = @version
    result
  end

  # Removes a document-level processing instruction — by target
  # (String/Symbol) or by 0-based index among the document's PIs
  # (Integer) (libleptris 1.9.9, upstream #612). Returns the removed
  # PI — pool-owned and valid until #free — or nil when nothing
  # matched.
  def remove_pi(target_or_index)
    raise Leptris::XML::UseAfterFreeError if @freed.state == :freed
    if target_or_index.is_a?(Integer)
      ptr = Leptris::XML::FFI.leptris_document_remove_pi(
        c_ptr, nil, target_or_index)
    else
      ptr = Leptris::XML::FFI.leptris_document_remove_pi(
        c_ptr, target_or_index.to_s, 0)
    end
    return nil if ptr.null?
    @version += 1
    Leptris::XML::Node.wrap(ptr, self)
  end

  # Append a document-level processing instruction. Returns the PI
  # node (epilog anchor — after the root; identity via
  # leptris_document_append_pi, libleptris 1.9.176 / #212).
  def add_pi(target, data = "")
    witness = Leptris::XML::FFI.leptris_document_append_pi(
      c_ptr, target.to_s, data.to_s)
    raise Leptris::XML::Error, "leptris_document_append_pi failed" if witness.null?
    @version += 1
    Leptris::XML::Node.wrap(witness, self)
  end

  # Remove a document-level PI or comment from the document
  # children chain (libleptris 1.9.176 / #212). The node stays
  # document-owned. Raises when the node is not in the chain.
  def remove_child(node)
    Leptris::XML::FFI.check_status(
      Leptris::XML::FFI.leptris_document_remove_child(c_ptr, node.c_ptr))
    @version += 1
    self
  end

  # Create an &name; entity reference node (libleptris 1.9.176 /
  # #212): serializes back verbatim once attached.
  def create_entity_reference(name)
    ptr = Leptris::XML::FFI.leptris_entity_ref_node_create(
      c_ptr, name.to_s)
    raise Leptris::XML::Error, "leptris_entity_ref_node_create failed" if ptr.null?
    Leptris::XML::Node.wrap_fresh(ptr, self, Leptris::XML::FFI::NODE_ENTITY_REF)
  end

  # The XML declaration (libleptris 1.9.176 / #212). `#version`
  # stays the mutation counter — the declaration reads are
  # xml_-prefixed.
  def xml_version
    Leptris::XML::FFI.leptris_document_version(c_ptr)
  end

  def xml_standalone
    v = Leptris::XML::FFI.leptris_document_standalone(c_ptr)
    v < 0 ? nil : (v == 1)
  end

  def xml_encoding
    Leptris::XML::FFI.leptris_document_encoding(c_ptr)
  end

  def xml_version=(value)
    Leptris::XML::FFI.check_status(
      Leptris::XML::FFI.leptris_document_set_version(c_ptr, value.to_s))
    value
  end

  def xml_encoding=(value)
    Leptris::XML::FFI.check_status(
      Leptris::XML::FFI.leptris_document_set_encoding(c_ptr, value.to_s))
    value
  end

  def xml_standalone=(value)
    Leptris::XML::FFI.check_status(
      Leptris::XML::FFI.leptris_document_set_standalone(c_ptr,
        value.nil? ? -1 : (value ? 1 : 0)))
    value
  end

  # The declaration as a NODE (leptris-ruby#459 ask 1): reads and
  # writes route to the document state; remove/unlink clears it.
  # nil when the document carries no declaration. One value object
  # per document — repeated reads return the same instance.
  def declaration
    return @declaration_node if @declaration_node
    return nil if xml_version.nil?
    @declaration_node = Leptris::XML::Declaration.new(self)
  end

  # Programmatic DOCTYPE (libleptris 1.9.176 / #212): create and
  # set the document's DOCTYPE (root name + optional PUBLIC/SYSTEM
  # ids); serializes in document position. Returns the DocType.
  def set_doctype(name, public_id: nil, system_id: nil)
    dt = Leptris::XML::FFI.leptris_document_set_doctype(
      c_ptr, name.to_s, public_id, system_id)
    raise Leptris::XML::Error, "leptris_document_set_doctype failed" if dt.null?
    @version += 1
    wrap_doctype(dt)
  end

  # Detached DOCTYPE token (leptris-ruby#459 ask 2): create now,
  # inspect while unattached, attach later via add_child. Nothing is
  # written to the document until the attach.
  def new_doctype(name, public_id: nil, system_id: nil)
    Leptris::XML::DocType.new_detached(self, name.to_s, public_id, system_id)
  end

  # Attach a detached DOCTYPE token (the two-phase facade contract):
  # routes through the engine's set_doctype and adopts the caller's
  # wrapper, so #doctype hands back the same node identity.
  def add_child(node)
    unless node.is_a?(Leptris::XML::DocType) && !node.attached?
      raise ArgumentError,
            "Document#add_child attaches a detached DocType, got #{node.class}"
    end
    dt = Leptris::XML::FFI.leptris_document_set_doctype(
      c_ptr, node.name, node.public_id, node.system_id)
    raise Leptris::XML::Error, "leptris_document_set_doctype failed" if dt.null?
    @version += 1
    node.attach!(dt)
    (@doctype_wrappers ||= {})[dt.address] = node
    node
  end

  # #1749: engine diag kind -> SyntaxError severity. FATAL = the
  # classes the strict lane raises on (element still open at EOF;
  # unescaped '<' in text, engine >= 1.9.364; a dropped malformed
  # entity reference, engine >= 1.10.15); the recover-class
  # records (stray close dropped/implicit close, duplicate attribute,
  # ...) and any future kind read :recoverable.
  DIAG_SEVERITY = {
    Leptris::XML::FFI::DIAG_KIND_UNCLOSED_ELEMENT => :fatal,
    Leptris::XML::FFI::DIAG_KIND_UNESCAPED_LT => :fatal,
    Leptris::XML::FFI::DIAG_KIND_MALFORMED_ENTITY_REF => :fatal
  }.freeze

  # Recovered-parse diagnostics (leptris-ruby#465): nokogiri parity
  # for the recover lane — the engine's parse diagnostics as
  # SyntaxError entries, empty for a clean parse. The engine
  # reader carries message + kind; position stays nil until the C
  # face exposes the diag line/column.
  def errors
    count = Leptris::XML::FFI.leptris_document_parse_diag_count(c_ptr)
    return [] if count.zero?
    count.times.map do |i|
      msg_buf = ::FFI::MemoryPointer.new(:char, 512)
      kind_buf = ::FFI::MemoryPointer.new(:int)
      ok = Leptris::XML::FFI.leptris_document_parse_diag(
        c_ptr, i, kind_buf, msg_buf, 512)
      next nil if ok.zero?
      # leptris-ruby#1771: the machine-readable code + position
      # (the §13.2.5 token name for HTML parse lints).
      code_buf = ::FFI::MemoryPointer.new(:char, 128)
      line_buf = ::FFI::MemoryPointer.new(:int)
      col_buf = ::FFI::MemoryPointer.new(:int)
      Leptris::XML::FFI.leptris_document_parse_diag_code(
        c_ptr, i, code_buf, 128, line_buf, col_buf)
      code = code_buf.read_string
      code = nil if code.empty?
      Leptris::XML::SyntaxError.new(
        msg_buf.read_string.force_encoding(Encoding::UTF_8),
        severity: DIAG_SEVERITY.fetch(kind_buf.read_int, :recoverable),
        line: line_buf.read_int.zero? ? nil : line_buf.read_int,
        column: col_buf.read_int.zero? ? nil : col_buf.read_int,
        code: code)
    end.compact
  end

  # Un-set the XML declaration (libleptris 1.9.204, upstream
  # #1229): the document stops being declaration-bearing and
  # serialization emits none — exactly as if the input had none.
  # Clears version/encoding and the standalone marker. Idempotent.
  # Returns self.
  def clear_declaration
    Leptris::XML::FFI.check_status(
      Leptris::XML::FFI.leptris_document_clear_declaration(c_ptr))
    @declaration_node = nil
    @version += 1
    self
  end

  # Un-set the document's DOCTYPE (libleptris 1.9.204, upstream
  # #1229). The DocType stays pool-owned and readable via #doctype
  # until #free; it leaves the child chain and the serializer's
  # view. Returns true when removed, false when the document had
  # none.
  def remove_doctype
    rc = Leptris::XML::FFI.leptris_document_remove_doctype(c_ptr)
    return false if rc == Leptris::XML::FFI::LEPTRIS_ERROR_NOT_FOUND
    Leptris::XML::FFI.check_status(rc)
    @version += 1
    true
  end

  # Append a document-level comment (epilog position, after the
  # root element) — the add_pi twin (libleptris 1.9.160, #1032;
  # parsed document-level comments round-tripped since 1.9.3/#578,
  # this is the writer). Returns self.
  def add_comment(content)
    witness = Leptris::XML::FFI.leptris_document_add_comment(
      c_ptr, content.to_s)
    raise Leptris::XML::Error,
      "leptris_document_add_comment failed" if witness.null?
    @version += 1
    self
  end

  # Marks the document read-only: tree mutations raise
  # Leptris::XML::ReadOnlyError, and read paths memoize aggressively
  # (names, content, children, attributes) since they can never go
  # stale. The C document is also frozen (advisory upstream). One-way.
  def readonly!
    Leptris::XML::NativeSeam.document_freeze(self)
    @readonly = true
    self
  end

  def readonly?
    @readonly == true
  end

  # True once #free has run (or the GC finalizer fired) — borrowed
  # handles check this before dereferencing their c_ptr.
  def freed?
    @freed.state == :freed || c_ptr.nil?
  end

  # Document-level comments — parsed <!-- ... --> outside the
  # root element, prolog then epilog, in document order (the
  # companion reader to #processing_instructions; libleptris
  # 1.9.3, upstream #578). Version-memoized like the PI list.
  def comments
    return @comments if @comments_version == @version
    count = Leptris::XML::FFI.leptris_document_comment_count(c_ptr)
    result = Array.new(count) do |i|
      Leptris::XML::FFI.leptris_document_comment_content(c_ptr, i)
    end
    @comments = result
    @comments_version = @version
    result
  end

  # The thread-global last-failure [line, column] (1-based), or nil
  # when no error is recorded — the position companion to
  # Document#last_error; populated by recover parses.
  def last_error_position
    line = ::FFI::MemoryPointer.new(:int)
    column = ::FFI::MemoryPointer.new(:int)
    begin
      Leptris::XML::FFI.leptris_last_error_position(line, column)
      line.read_int.zero? && column.read_int.zero? ? nil :
        [line.read_int, column.read_int]
    ensure
      line.free
      column.free
    end
  end

  # The most recent error recorded against this document, or nil.
  def last_error
    msg = Leptris::XML::FFI.leptris_document_last_error(c_ptr)
    msg.nil? || msg.empty? ? nil : msg
  end

  def name; "document"; end
  def document; self; end
  def encoding
    return nil if c_ptr.nil?
    Leptris::XML::FFI.leptris_document_encoding(c_ptr)
  end

  include Leptris::XML::Searchable
end
