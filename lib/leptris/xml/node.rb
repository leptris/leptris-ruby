# frozen_string_literal: true

class Leptris::XML::Node
  # TODO.perf/19: @c_address is the canonical truth; the Pointer
  # materializes only when actually read (most wrappers' Pointers
  # never are — hot reads are memoized or address-based).
  def c_ptr
    @c_ptr ||= ::FFI::Pointer.new(@c_address)
  end


  # The Integer twin of #c_ptr — reading it never materializes a
  # Pointer (the native faces take addresses).
  def c_address
    @c_address
  end

  # Iterparse-yielded elements are owned by an IterationScope (the
  # internal lifetime/memoization authority) — the public #document
  # answers nil for them, per the documented contract.
  # Precomputed at construction (TODO.perf/24): scope ownership
  # is fixed for a node's lifetime — nil for iterparse yields.
  def document
    @pub_document
  end

  def initialize(c_ptr, document, parent: nil, node_type: nil)
    @c_ptr = c_ptr
    @c_address = c_ptr&.address
    @document = document
    @parent = parent
    # Structural-memo stamp (TODO.perf/13): a constructor-seeded
    # @parent is true AS OF the document's current version; any
    # mutation advances the version and forces re-derivation. A
    # NIL constructor parent means UNKNOWN, not "no parent" — the
    # engine may attach during creation (create_child), so an
    # unstamped memo must derive rather than trust nil.
    @parent_version = parent ? document&.version : nil
    # Computed once: structural stamps apply to document-owned
    # nodes only (scope-owned iterparse elements move without
    # their scope's version advancing — see #parent). An ivar
    # keeps the memo-hit path free of method dispatch.
    @structure_memoizable =
      !document.nil? && !document.is_a?(Leptris::XML::IterationScope)
    @pub_document = @structure_memoizable ? document : nil
    # TODO.perf/25: pure address-based native reads touch no
    # cache — safe for scope-owned (iterparse) elements too.
    @addr_reads_fast = !!defined?(Leptris::XML::NATIVE_FAST)
    # NATIVE_FAST availability is fixed at load time before any
    # node exists, so the conjunction with document-ownership is
    # construct-time constant — the hot gates read one ivar.
    @native_fast = @structure_memoizable &&
                   defined?(Leptris::XML::NATIVE_FAST) ? true : false
    # wrap() already calls leptris_node_get_type for dispatch; reusing
    # the result makes every predicate and #type call FFI-free.
    @node_type = node_type
  end

  # True when this node's owning context is an IterationScope
  # (iterparse-yielded) rather than a Document.
  def scope_owned?
    @document.is_a?(Leptris::XML::IterationScope)
  end
  private :scope_owned?

  # node_type: callers holding a batch-fetched kind (the XPath
  # result-set batch fills out_kinds) pass it so the wrap skips the
  # get_type dispatch; nil (the default) dispatches as before.
  # Factory variant: the pointer was JUST created by the engine,
  # so the cache lookup is a guaranteed miss — skip straight to
  # construction and store (identity still survives attach).
  def self.wrap_fresh(c_ptr, document, node_type)
    node = construct(c_ptr, document, nil, node_type, nil)
    if document
      cache = document.wrapper_cache
      cache[c_ptr.address] = node
    end
    node
  end

  def self.wrap(c_ptr, document, parent: nil, node_type: nil, result_value: nil)
    # Per-document weak-ref cache. Returns the existing wrapper when the
    # same c_ptr is wrapped twice (common in children/sibling walks,
    # repeated xpath queries, traverse-then-access patterns). The cache
    # dies with the document so no stale entries. The miss path
    # resolves the cache and address once — a cold walk wraps every
    # node exactly once and pays both only on the store.
    if document
      cache = document.wrapper_cache
      address = c_ptr.address
      if (cached = cache[address])
        # The shared cache also holds NativeNodes (opt-in layer).
        # Only return a hit when it is a binding Node subclass —
        # otherwise fall through and construct the binding wrapper
        # (both views of the same C node can coexist; the native
        # entry stays under its own key-path via NativeNode.from).
        return cached if cached.is_a?(Leptris::XML::Node)
      end
    end

    node_type ||= Leptris::XML::FFI.leptris_node_get_type(c_ptr)
    node = construct(c_ptr, document, parent, node_type, result_value)

    cache[address] = node if document
    node
  end

  # The single type-dispatch construction authority shared by wrap
  # (cache-checked) and wrap_fresh (factory path).
  def self.construct(c_ptr, document, parent, node_type, result_value)
    case node_type
    when Leptris::XML::FFI::NODE_ELEMENT
      Leptris::XML::Element.new(c_ptr, document, parent: parent, node_type: node_type)
    when Leptris::XML::FFI::NODE_TEXT
      Leptris::XML::Text.new(c_ptr, document, parent: parent, node_type: node_type)
    when Leptris::XML::FFI::NODE_SYNTHETIC_TEXT
      # Sequence/map/array items: value captured by the NodeSet at
      # materialization (only the result handle can read them).
      Leptris::XML::ResultText.new(
        c_ptr, document, result_value, parent: parent, node_type: node_type)
    when Leptris::XML::FFI::NODE_ATTRIBUTE
      # ruby#153: synthetic attribute result nodes carry their
      # name/value in the result handle — the NodeSet captures
      # them at materialization (result_value is a {name:, value:,
      # owner:} hash; the single-node seam captures the same way).
      # moxml#679: the captured owner anchors prefix resolution.
      rv = result_value || {}
      parent = if parent.nil? && rv[:owner]
                 wrap(rv[:owner], document)
               else
                 parent
               end
      Leptris::XML::ResultAttr.new(
        c_ptr, document, rv[:name], rv[:value],
        parent: parent, node_type: node_type)
    when Leptris::XML::FFI::NODE_COMMENT
      Leptris::XML::Comment.new(c_ptr, document, parent: parent, node_type: node_type)
    when Leptris::XML::FFI::NODE_CDATA
      Leptris::XML::CDATA.new(c_ptr, document, parent: parent, node_type: node_type)
    when Leptris::XML::FFI::NODE_PI
      Leptris::XML::ProcessingInstruction.new(c_ptr, document, parent: parent, node_type: node_type)
    when Leptris::XML::FFI::NODE_ENTITY_REF
      Leptris::XML::EntityReference.new(c_ptr, document, parent: parent, node_type: node_type)
    else
      new(c_ptr, document, parent: parent, node_type: node_type)
    end
  end
  private_class_method :construct

  def name
    raise NotImplementedError, "#{self.class}#name not implemented"
  end

  def content
    raise NotImplementedError, "#{self.class}#content not implemented"
  end

  # Dispatching defs, not alias_method: an alias snapshots this base
  # #content (the raise), so subclass overrides would never be seen
  # through the alias. A plain method resolves #content per-call.
  def text
    content
  end

  def inner_text
    content
  end

  def type
    return @node_type if @node_type
    ensure_alive!
    @node_type = Leptris::XML::FFI.leptris_node_get_type(c_ptr)
  end
  alias_method :node_type, :type

  def element?;  type == Leptris::XML::FFI::NODE_ELEMENT;  end

  # The ext bulk path applies to document-owned trees only:
  # scope-owned (iterparse) elements ride the IterationScope seam.
  # Precomputed at construction (TODO.perf/17) — one ivar read.
  def native_fast_children?
    @native_fast
  end

  # TODO.perf/25: the bulk children faces accept the
  # IterationScope itself (its @wrapper_cache resets per yield —
  # recycled addresses cannot collide — and its @version advances
  # per yield and on mutation), so streaming children ride the
  # one-pass materialization too. The scope-aware stamps live in
  # the C face.
  def native_bulk_children?
    defined?(Leptris::XML::NATIVE_FAST)
  end

  # Content-defined 64-bit Merkle digest of this subtree
  # (libleptris 1.9.99, #869): element name/prefix/resolved
  # namespace URI, attributes sorted and first-wins-deduplicated,
  # children hashed in document order — no addresses participate,
  # so equal trees hash equal across processes. Equality implies
  # subtree equivalence; inequality implies nothing (descend).
  # +drop_ws+ skips whitespace-only text nodes.
  def digest(drop_ws: false)
    ensure_alive!
    Leptris::XML::FFI.leptris_node_digest(
      c_ptr, drop_ws ? 1 : 0)
  end
  def text?;     type == Leptris::XML::FFI::NODE_TEXT;     end
  def comment?;  type == Leptris::XML::FFI::NODE_COMMENT;  end
  def cdata?;    type == Leptris::XML::FFI::NODE_CDATA;    end
  def processing_instruction?
    type == Leptris::XML::FFI::NODE_PI
  end
  alias_method :pi?, :processing_instruction?

  # Version-stamped structural memo (TODO.perf/13): derive once,
  # re-derive after any mutation that advances the owning
  # document's version. Fixes the stale seeded @parent after a
  # move (FFI children walks seed it; the move never cleared it).
  # Scope-owned (iterparse) elements never memoize: a scope element
  # adopted into a document moves without its scope's version
  # advancing, so a stamp would lie.
  def parent
    if @structure_memoizable && @parent_version == @document.version
      return @parent
    end
    ensure_alive!
    ptr = Leptris::XML::FFI.leptris_node_parent(c_ptr)
    result = ptr.null? ? nil : Leptris::XML::Node.wrap(ptr, @document)
    if @document
      @parent = result
      @parent_version = @document.version
    end
    result
  end

  # Derive the parent WITHOUT stamping the structural memo. The
  # adoption lift reads the child's source scope BETWEEN the
  # mutation gate's version bump and the engine move — a stamped
  # #parent there would record post-bump versions carrying
  # pre-move truth. Ancestor walks that run inside mutations use
  # this; #namespaces itself is memoized, so stable trees pay the
  # unstamped derivation at most once per version.
  def unstamped_parent
    ensure_alive!
    ptr = Leptris::XML::FFI.leptris_node_parent(c_ptr)
    ptr.null? ? nil : Leptris::XML::Node.wrap(ptr, @document)
  end

  # Mutation sites move nodes ACROSS documents: the moved node's
  # stamps reference the source document's version, which the move
  # does not advance. Clear them and advance the source version
  # (its other nodes hold parent/sibling stamps the move invalidates).
  def invalidate_structural_stamps!
    @parent_version = nil
    @next_sibling_version = nil
    @previous_sibling_version = nil
  end

  # Mutation-site helper: when +node+ moves into +target_document+
  # from a different one, the move invalidates the node's own
  # structural stamps (stamped against the SOURCE version) and the
  # source document's sibling/parent stamps. Scope-owned nodes
  # answer nil from #document and never memoize — nothing to do.
  # leptris#1636: after an address-based attach the engine may have
  # adopted a cross-pool child BY COPY — the wrapper must follow the
  # installed node, or it addresses the foreign original, freed with
  # its source document (the Windows SEGV in fast_element_xml).
  # leptris-ruby#784: a cross-document attach ALWAYS re-homes the
  # caller's wrapper — onto the installed copy (copy adoption) or the
  # moved original (an absorbed source's splice is by reference, the
  # SAME address under a NEW document). Same-address rebases must
  # therefore not be skipped.
  def self.rebase_installed!(node, installed_address, target_document)
    return if installed_address.nil? || installed_address.zero?
    return if installed_address == node.c_address &&
              node.document.equal?(target_document)

    node.rebase_to(installed_address, target_document)
  end

  # Point the wrapper at a different native node and forget every
  # memo derived from the old one. The owning document follows
  # +new_document+ (post-adoption, the node lives in the target).
  # The per-document identity caches follow too: the old document
  # forgets the wrapper (that address now names a detached source
  # node), the new one maps the installed address to THIS wrapper so
  # every later wrap answers the caller's object (Nokogiri's moved-
  # node identity).
  def rebase_to(installed_address, new_document)
    old_document = @document
    old_address = @c_address
    @c_address = installed_address
    @c_ptr = nil
    reset_read_memos!
    @document = new_document
    recompute_ownership_flags!
    if old_document && !old_document.equal?(new_document)
      cache = old_document.wrapper_cache
      cache.delete(old_address) if cache[old_address].equal?(self)
    end
    new_document.wrapper_cache[installed_address] = self if new_document
    nil
  end

  # The ownership facts are construction-time constants of the
  # wrapper (TODO.perf/13-25) — a rebase onto a document-owned node
  # recomputes them for the new owner (a docless #376 wrapper that
  # adopts into a document becomes memoizable + native-fast).
  def recompute_ownership_flags!
    scope = @document.is_a?(Leptris::XML::IterationScope)
    @structure_memoizable = !@document.nil? && !scope
    @pub_document = @structure_memoizable ? @document : nil
    @native_fast = (@structure_memoizable &&
                    defined?(Leptris::XML::NATIVE_FAST)) ? true : false
    @addr_reads_fast = !!defined?(Leptris::XML::NATIVE_FAST)
    nil
  end
  private :recompute_ownership_flags!

  # Every version-stamped read memo is keyed on the owning document's
  # version; after a rebase the document AND the native node change,
  # so a stamp from the old life can never be compared (two
  # documents may carry the same version counter). Drop stamps AND
  # values: a retained value is a wrapper minted under the SOURCE
  # document (a parent, a child list) — keeping it pinned the source
  # for the moved node's whole life (#784, the FFI-lane shape).
  def reset_read_memos!
    invalidate_structural_stamps!
    @parent = nil
    @next_sibling = nil
    @previous_sibling = nil
    @children = nil
    @children_version = nil
    @first_element_child = nil
    @first_element_child_version = nil
    @element_children = nil
    @element_children_version = nil
    @path = nil
    @path_version = nil
    @css_path = nil
    @css_path_version = nil
    @content = nil
    @content_version = nil
    @name = nil
    @name_version = nil
    @keys = nil
    @keys_version = nil
    @values = nil
    @values_version = nil
    @attributes = nil
    @attributes_version = nil
    @attr_values = nil
    @attribute_pairs = nil
    @attribute_pairs_version = nil
    @attribute_nodes = nil
    @attribute_nodes_version = nil
    @namespace = nil
    @namespace_version = nil
    @namespace_definitions = nil
    @namespace_definitions_version = nil
    @namespaces = nil
    @namespaces_version = nil
    nil
  end

  def self.invalidate_cross_document!(node, target_document)
    source = node.document
    return if source.nil? || source.equal?(target_document)
    node.invalidate_structural_stamps!
    source.advance_version
  end

  # Borrowed-handle lifetime: every c_ptr dereference is valid only
  # while the owning document lives. Parentless nodes (iterparse
  # yields) cannot validate and are skipped. The guard runs before
  # every uncached FFI dispatch, so it uses the cheapest sufficient
  # check: #free nils the document's c_ptr, and the GC-finalizer
  # path cannot fire while any handle (which strongly references
  # the document) exists. Document#freed? remains the accurate
  # public predicate.
  def ensure_alive!
    if @document && @document.c_ptr.nil?
      raise Leptris::XML::UseAfterFreeError,
        "owning document has been freed — handle used on #{inspect}"
    end
  end

  # Raises ReadOnlyError when the owning document was marked readonly,
  # UseAfterFreeError when it was freed. Every node-level mutation
  # passes through this gate, so it is where the document's mutation
  # version advances — the invalidation behind writable-document
  # memoization. Bumping before the C call is conservative: a failed
  # mutation merely discards memos. Docless wrappers (#376) mutate
  # fine — they memoize nothing, so there is no version to advance.
  def ensure_writable!
    ensure_alive!
    if readonly_document?
      raise Leptris::XML::ReadOnlyError,
        "document is readonly — mutation attempted on #{inspect}"
    end
    @document&.advance_version
    nil
  end

  # Readonly is one-way, so caching TRUE is sound: once observed,
  # the document is readonly forever. FALSE stays uncached (the
  # document may still flip). Saves the document round-trip on
  # per-read guards.
  def readonly_document?
    return true if instance_variable_defined?(:@readonly_document)
    return false unless @document&.readonly?
    @readonly_document = true
  end

  # A node's source position never changes — first read wins.
  def line
    return @line if defined?(@line)
    ensure_alive!
    @line = Leptris::XML::FFI.leptris_node_line(c_ptr)
  end

  # Full parser-recorded position (libleptris 1.9.180, #1124):
  # {line:, col_start:, col_end:} in Jing's diagnostic
  # convention; zeros for programmatically-created nodes. First
  # read wins (positions never change).
  def source_position
    return @source_position if defined?(@source_position)
    ensure_alive!
    out = Leptris::XML::FFI::SourcePosition.new
    Leptris::XML::FFI.leptris_node_source_position(c_ptr, out)
    @source_position = { line: out[:line], col_start: out[:col_start],
                         col_end: out[:col_end] }
  end

  # Byte offset of the node's markup in its parse source (the '<'
  # of the tag; libleptris 1.9.162, #1039 — the position descriptor
  # CALLBACK rows echo). 0 when unknown: mutation-created nodes, or
  # documents >= 2 GiB.
  def byte_offset
    return @byte_offset if defined?(@byte_offset)
    ensure_alive!
    @byte_offset = Leptris::XML::FFI.leptris_node_byte_offset(c_ptr)
  end

  def <=>(other)
    return nil unless other.is_a?(Leptris::XML::Node)
    return nil unless @document == other.document
    ensure_alive!
    Leptris::XML::FFI.leptris_node_compare(c_ptr, other.c_ptr)
  end

  def child
    ensure_alive!
    ptr = Leptris::XML::FFI.leptris_node_first_child(c_ptr)
    return nil if ptr.null?
    Leptris::XML::Node.wrap(ptr, @document, parent: as_element_or_self)
  end

  def children
    # Immutable in readonly mode: the batch fetch plus wrapper
    # construction is paid once. The kinds ride the batch
    # (leptris_node_children_ex), so no per-child get_type.
    return @children if memo_hit?(@children_version)
    ensure_alive!
    if native_bulk_children?
      # TODO.perf/01 tail: one C pass constructs every binding
      # wrapper (class dispatch + ivars + identity cache) — the
      # per-child Ruby wrap frames disappear.
      nodes = Leptris::XML::Native.bulk_children(@document, @c_address)
      result = Leptris::XML::NodeSet.new(@document, nodes)
      if @document
        @children = result
        @children_version = @document.version
      end
      return result
    end
    parent = as_element_or_self
    pointers, kinds = Leptris::XML::FFI.fetch_children(c_ptr)
    nodes = Array.new(pointers.size) do |i|
      Leptris::XML::Node.wrap(pointers[i], @document,
                              parent: parent, node_type: kinds[i])
    end
    result = Leptris::XML::NodeSet.new(@document, nodes)
    if @document
      @children = result
      @children_version = @document.version
    end
    result
  end

  def next_sibling
    if @structure_memoizable && @next_sibling_version == @document.version
      return @next_sibling
    end
    ensure_alive!
    ptr = Leptris::XML::FFI.leptris_node_next_sibling(c_ptr)
    result = ptr.null? ? nil : Leptris::XML::Node.wrap(ptr, @document, parent: @parent)
    if @document
      @next_sibling = result
      @next_sibling_version = @document.version
    end
    result
  end
  alias_method :next, :next_sibling

  def previous_sibling
    if @structure_memoizable && @previous_sibling_version == @document.version
      return @previous_sibling
    end
    ensure_alive!
    ptr = Leptris::XML::FFI.leptris_node_previous_sibling(c_ptr)
    result = ptr.null? ? nil : Leptris::XML::Node.wrap(ptr, @document, parent: @parent)
    if @document
      @previous_sibling = result
      @previous_sibling_version = @document.version
    end
    result
  end
  alias_method :previous, :previous_sibling

  def first_element_child
    return @first_element_child if memo_hit?(@first_element_child_version)
    ensure_alive!
    # TODO.perf/30: one C walk (the FFI scan paid two calls per
    # skipped non-element sibling).
    if @addr_reads_fast
      result = Leptris::XML::Native.first_element_child(
        @document, @c_address)
      if @document
        @first_element_child = result
        @first_element_child_version = @document.version
      end
      return result
    end
    # Raw pointer scan: non-element siblings are typed with one C
    # call each — never wrapped, never cached — and the found
    # element carries the ELEMENT hint into the wrap.
    ptr = Leptris::XML::FFI.leptris_node_first_child(c_ptr)
    result = nil
    until ptr.nil? || ptr.null?
      if Leptris::XML::FFI.leptris_node_get_type(ptr) ==
          Leptris::XML::FFI::NODE_ELEMENT
        result = Leptris::XML::Node.wrap(
          ptr, @document, parent: as_element_or_self,
          node_type: Leptris::XML::FFI::NODE_ELEMENT)
        break
      end
      ptr = Leptris::XML::FFI.leptris_node_next_sibling(ptr)
    end
    if @document
      @first_element_child = result
      @first_element_child_version = @document.version
    end
    result
  end

  def last_element_child
    # TODO.perf/30: one C walk — the batch fetch materialized
    # every child pointer to keep one.
    if @addr_reads_fast
      return Leptris::XML::Native.last_element_child(
        @document, @c_address)
    end
    if is_a?(Leptris::XML::Element)
      kids = Leptris::XML::FFI.fetch_element_children(c_ptr)
      return nil if kids.empty?
      return Leptris::XML::Node.wrap(
        kids.last, @document, parent: self,
        node_type: Leptris::XML::FFI::NODE_ELEMENT)
    end
    children.reverse_each.find(&:element?)
  end

  def element_children
    return @element_children if memo_hit?(@element_children_version)
    ensure_alive!
    # Element receivers ride the element-only batch: text/comment
    # children are never wrapped (nor their get_type paid — the
    # ELEMENT hint rides along). Other nodes keep the filter.
    result =
      if native_bulk_children?
        Leptris::XML::Native.bulk_element_children(@document, @c_address)
      elsif is_a?(Leptris::XML::Element)
        parent = as_element_or_self
        Leptris::XML::FFI.fetch_element_children(c_ptr).map do |ptr|
          Leptris::XML::Node.wrap(ptr, @document, parent: parent,
                                  node_type: Leptris::XML::FFI::NODE_ELEMENT)
        end
      else
        children.select(&:element?)
      end
    if @document
      @element_children = result
      @element_children_version = @document.version
    end
    result
  end
  alias_method :elements, :element_children

  def next_element
    sibling = next_sibling
    sibling = sibling.next_sibling until sibling.nil? || sibling.element?
    sibling
  end

  def previous_element
    sibling = previous_sibling
    sibling = sibling.previous_sibling until sibling.nil? || sibling.element?
    sibling
  end

  def unlink
    if @native_fast
      Leptris::XML::Native.unlink_binding_node(@document, @c_address)
      @parent = nil
      return self
    end
    ensure_writable!
    Leptris::XML::FFI.check_status(
      Leptris::XML::FFI.leptris_node_unlink(c_ptr))
    @parent = nil
    self
  end
  alias_method :remove, :unlink

  # Visits the subtree with ONE C call (leptris_node_visit,
  # libleptris 1.9.20 — upstream #645a): elements yield twice —
  # (node, true, depth) before their children, (node, false, depth)
  # after the subtree completes — every other kind once with
  # entering=true; depth counts element levels from the receiver.
  # No NodeSet, pointer array, or children memo per level: the
  # leanest full-subtree iteration the binding offers (a document
  # receiver walks the document child chain). The walk is read-only
  # — mutate only between visits.
  #
  #     root.visit { |node, entering, depth| ... }
  def visit(&block)
    return enum_for(:visit) unless block
    ensure_alive!
    # TODO.perf/27: the ext's callback rb_yields directly — no
    # FFI::Function closure per call.
    if @addr_reads_fast
      Leptris::XML::Native.visit_binding(@document, @c_address,
                                          &block)
      return self
    end
    document = @document
    visitor = ::FFI::Function.new(
      :void, [:pointer, :pointer, :int, :int], blocking: true) do |_, node_ptr, entering, depth|
      block.call(
        Leptris::XML::Node.wrap(node_ptr, document),
        entering == 1, depth)
    end
    Leptris::XML::FFI.leptris_node_visit(c_ptr, visitor, nil)
    self
  end

  # Visits the subtree with ONE C call, yielding ONCE per node
  # (leptris_node_visit_entering, libleptris #1332): every node —
  # elements included — yields (node, true, depth) exactly once, on
  # entering. Halves the C-callback invocations against #visit for
  # walks that never acted on the leaving half (the family-walk
  # shape); the halving happens in the engine, not in a per-node
  # Ruby filter. Same order and depths as #visit; read-only.
  #
  #     root.visit_entering { |node, entering, depth| ... }
  def visit_entering(&block)
    return enum_for(:visit_entering) unless block
    ensure_alive!
    if @addr_reads_fast
      Leptris::XML::Native.visit_entering_binding(@document,
                                                  @c_address, &block)
      return self
    end
    document = @document
    visitor = ::FFI::Function.new(
      :void, [:pointer, :pointer, :int, :int], blocking: true) do |_, node_ptr, entering, depth|
      block.call(
        Leptris::XML::Node.wrap(node_ptr, document),
        entering == 1, depth)
    end
    Leptris::XML::FFI.leptris_node_visit_entering(c_ptr, visitor, nil)
    self
  end

  # Walks the subtree in post-order DFS (matches Nokogiri's
  # semantics): the receiver, its descendants, nothing else.
  #
  # One FFI call dispatches the whole walk; the C engine invokes the
  # callback once per visited node (the only per-node cost is the
  # C-to-Ruby callback dispatch, not FFI round-trips).
  #
  # Subtree-bounded by abort-at-self (leptris-ruby#89): the C
  # walker was never bounded — after visiting the receiver it
  # pushes the receiver's NEXT SIBLING and continues to the end of
  # the document chain. In post-order the receiver is the LAST
  # node of its own subtree, so returning non-zero at self stops
  # the walk exactly at the boundary (the C loop honors a non-zero
  # callback return). The self comparison is by address; the
  # receiver's handle is stable for the walk's duration.
  #
  # Exceptions raised by the block are re-raised after the walk
  # (leptris-ruby#90): a rescue inside the callback stashes the
  # exception and returns non-zero, aborting the C walk — without
  # it the FFI dispatch silently swallowed the exception and the
  # walk continued with partially processed data.
  def traverse(&block)
    return enum_for(:traverse) unless block
    ensure_alive!
    # TODO.perf/27: post-order + abort-at-self + stash-abort-raise
    # all preserved in the C callback (walk state on its stack).
    # The block forwards explicitly — rb_yield needs it on the C
    # entry's own frame.
    if @addr_reads_fast
      Leptris::XML::Native.traverse_binding(@document, @c_address,
                                             &block)
      return self
    end
    error = nil
    self_address = @c_address
    callback = ::FFI::Function.new(:int, [:pointer, :pointer], blocking: true) do |node_ptr, _|
      begin
        yield Leptris::XML::Node.wrap(node_ptr, @document)
        node_ptr.address == self_address ? 1 : 0
      rescue Exception => e # rubocop:disable Lint/RescueException
        error = e
        1
      end
    end
    Leptris::XML::FFI.leptris_node_traverse(
      c_ptr, Leptris::XML::FFI::TRAVERSE_POST_ORDER, callback, nil)
    raise error if error
    self
  end

  def path
    return @path if memo_hit?(@path_version)
    ensure_alive!
    result = if @addr_reads_fast
               Leptris::XML::Native.fast_path(@c_address)
             else
               str_ptr = Leptris::XML::FFI.leptris_node_get_xpath(c_ptr)
               str_ptr.null? ? nil : Leptris::XML::FFI.read_owned_string(str_ptr)
             end
    if @document
      @path = result
      @path_version = @document.version
    end
    result
  end

  def css_path
    return @css_path if memo_hit?(@css_path_version)
    result =
      if path.nil?
        nil
      else
        path.split("/").filter_map do |part|
          next nil if part.empty?
          part.gsub(/\[(\d+)\]/, ':nth-of-type(\1)')
        end.join(" > ")
      end
    if @document
      @css_path = result
      @css_path_version = @document.version
    end
    result
  end

  # Deep copy in a NEW document via Document.copy_of (the single
  # copy seam — comment/PI children and namespaces both survive,
  # #696/#721/#812; the copier is pool-threaded, ~2.3x Nokogiri;
  # non-element kinds rebuild by value — #161).
  def dup
    ensure_alive!
    # TODO.perf/30: elements copy in one C dispatch (engine
    # create + handle + element_copy + rooted wrap). The
    # namespace lift stays a Ruby decision — the copy_of seam's
    # semantics (#696/#721/#812) run below when needed.
    if element? && @addr_reads_fast
      doc = Leptris::XML::Native.copy_binding_element(
        @document, @c_address)
      unless doc.nil?
        # copy_of's contract returns the copied ROOT (the last
        # expression of the root= assignment), not the document.
        copied = doc.root
        unless Leptris::XML::Element.skip_adoption_lift?(copied)
          Leptris::XML::Element.lift_namespaces_for_adoption(copied, {})
        end
        return copied
      end
    end
    Leptris::XML::Document.copy_of(self)
  end
  alias_method :clone, :dup

  def ==(other)
    return true if equal?(other)
    # A node crossing the native layer and one from the FFI wrapper are
    # two Ruby objects for the SAME C node (Leptris::XML::NativeNode is
    # not a Node subclass — leptris-ruby#863): compare the addresses.
    if defined?(Leptris::XML::NativeNode) &&
       other.is_a?(Leptris::XML::NativeNode)
      return c_address == other.address
    end
    return false unless other.is_a?(Leptris::XML::Node)
    c_ptr == other.c_ptr
  end

  def inspect
    "#<#{self.class.name} ptr=#{c_ptr}>"
  end

  protected

  # A memo is valid while the document's mutation version has not
  # advanced since that memo was stored. Each memoized field carries
  # its OWN stamp — a shared node-level stamp would let one field's
  # recompute resurrect another field's stale memo. Readonly
  # documents never advance the version, so their memos are forever
  # valid (ADR 0003 semantics); writable documents gain memos
  # between mutations.
  def memo_hit?(stamp)
    @document && stamp == @document.version
  end

  def as_element_or_self
    is_a?(Leptris::XML::Element) ? self : nil
  end

  include Leptris::XML::Searchable
end
