# frozen_string_literal: true

require "spec_helper"

# leptris-ruby#784 — cross-document attach contract.
#
# The engine ADOPTS BY COPY at a cross-document splice (#1528): the
# installed node is carved in the TARGET's pool, and the source
# original is detached (the binding's move semantics). Nothing in
# the target tree borrows the source pool — except when the source
# was absorbed (`Document#absorb`, #1548), where the splice moves by
# reference and the pool IS the absorber's.
#
# Three consequences pinned here:
#
# 1. The caller's node object must behave like Nokogiri's moved
#    node AFTER the attach: `node.document == parent.document`,
#    `node.parent == parent`, and its address is the INSTALLED node
#    (the copy, or the moved original for an absorbed source) —
#    not the detached source original the wrapper was minted on.
# 2. A copy-donor source is NOT retained by the target: the target
#    holds no reference to its pool, so once the caller drops the
#    source Document (and no wrapper pins it) it is GC-able.
# 3. A borrowed (absorbed) source keeps the #1548/#1557 guarantee:
#    the absorber owns its pool while nodes from it live in the
#    absorber's tree; a source that only ever donated copies is
#    released once the Ruby side drops it (engine
#    `leptris_document_unabsorb`).
RSpec.describe "cross-document attach re-homes the caller's node (#784)" do
  def parse(xml)
    Leptris::XML::Document.parse(xml)
  end

  it "add_child rebases the caller's wrapper onto the installed copy" do
    doc = parse("<r/>")
    scratch = parse("<s><new attr='v'>t</new></s>")
    node = scratch.root.element_children.first
    source_addr = node.c_address

    returned = doc.root.add_child(node)

    expect(returned).to equal(node)
    expect(node.document).to equal(doc)
    expect(node.parent).to equal(doc.root)
    expect(node.c_address).not_to eq(source_addr)
    expect(doc.root.element_children.first).to equal(node)
    expect(node.name).to eq("new")
    expect(node["attr"]).to eq("v")
    expect(node.content).to eq("t")
  end

  it "the rebased wrapper's subtree answers the target document" do
    doc = parse("<r/>")
    scratch = parse("<s><new><kid>t</kid></new></s>")
    node = scratch.root.element_children.first

    doc.root.add_child(node)
    kid = node.element_children.first

    expect(kid).not_to be_nil
    expect(kid.document).to equal(doc)
    expect(kid.parent).to equal(node)
    expect(kid.content).to eq("t")
  end

  it "the rebased wrapper survives the source document free (#1528)" do
    doc = parse("<r/>")
    scratch = parse("<s><new><cite key='k'>A</cite></new></s>")
    node = scratch.root.element_children.first
    doc.root.add_child(node)

    scratch.free

    expect(node.name).to eq("new")
    expect(node.element_children.first["key"]).to eq("k")
    expect(doc.root.to_xml).to eq(%(<r><new><cite key="k">A</cite></new></r>))
  end

  it "prepend_child / add_next_sibling / add_previous_sibling rebase" do
    doc = parse("<r><keep/></r>")
    anchor = doc.root.element_children.first

    s1 = parse("<s><pre/></s>")
    n1 = s1.root.element_children.first
    first = doc.root.prepend_child(n1)
    expect(first).to equal(n1)
    expect(n1.document).to equal(doc)
    expect(n1.parent).to equal(doc.root)
    expect(doc.root.element_children.first).to equal(n1)

    s2 = parse("<s><nxt/></s>")
    n2 = s2.root.element_children.first
    after = anchor.add_next_sibling(n2)
    expect(after).to equal(n2)
    expect(n2.document).to equal(doc)
    expect(n2.parent).to equal(doc.root)
    expect(anchor.next_sibling).to equal(n2)

    s3 = parse("<s><prv/></s>")
    n3 = s3.root.element_children.first
    before = anchor.add_previous_sibling(n3)
    expect(before).to equal(n3)
    expect(n3.document).to equal(doc)
    expect(n3.parent).to equal(doc.root)
    expect(anchor.previous_sibling).to equal(n3)
    expect(doc.root.element_children.map(&:name)).to eq(%w[pre prv keep nxt])
  end

  it "append_children rebases every foreign child onto its installed copy" do
    doc = parse("<r/>")
    scratch = parse("<s><a>1</a><b>2</b></s>")
    kids = scratch.root.element_children.to_a
    source_addrs = kids.map(&:c_address)

    returned = doc.root.append_children(kids)

    expect(returned).to equal(kids)
    expect(kids.map(&:document).uniq).to eq([doc])
    expect(kids.map(&:c_address)).not_to eq(source_addrs)
    expect(doc.root.element_children.to_a).to eq(kids)
    expect(kids.map(&:parent).uniq).to eq([doc.root])
  end

  it "root= rebases the assigned foreign element onto the installed root" do
    doc = Leptris::XML::Document.create
    scratch = parse("<s/>")
    el = scratch.create_element("made")
    el["id"] = "9"
    source_addr = el.c_address

    doc.root = el

    expect(doc.root).to equal(el)
    expect(el.document).to equal(doc)
    expect(el.c_address).not_to eq(source_addr)
    el["k"] = "v"
    expect(doc.root.to_xml).to eq(%(<made id="9" k="v"/>))
  end

  it "a foreign leaf (text) child rebases onto the installed copy" do
    doc = parse("<r/>")
    scratch = parse("<s>hello</s>")
    text = scratch.root.children.find(&:text?)
    source_addr = text.c_address

    returned = doc.root.add_child(text)

    expect(returned).to equal(text)
    expect(text.document).to equal(doc)
    expect(text.parent).to equal(doc.root)
    expect(text.c_address).not_to eq(source_addr)
    expect(text.content).to eq("hello")
    expect(doc.root.to_xml).to eq(%(<r>hello</r>))
  end

  it "an absorbed source moves by reference and rebases onto the target" do
    doc = parse("<r/>")
    scratch = parse("<s><sec id='a'><p>t</p></sec></s>")
    doc.absorb(scratch)
    sec = scratch.root.element_children.first
    addr = sec.c_address

    returned = doc.root.add_child(sec)

    expect(returned).to equal(sec)
    expect(sec.c_address).to eq(addr) # absorbed: move by reference
    expect(sec.document).to equal(doc)
    expect(sec.parent).to equal(doc.root)
    expect(doc.root.element_children.first).to equal(sec)
    expect(sec.element_children.first.document).to equal(doc)
  end

  it "absorbed sibling and prepend splices install and rebase (not drop)" do
    doc = parse("<r><keep/></r>")
    anchor = doc.root.element_children.first

    src1 = parse("<s><after/></s>")
    doc.absorb(src1)
    n1 = src1.root.element_children.first
    ret1 = anchor.add_next_sibling(n1)
    expect(ret1).to equal(n1)
    expect(n1.document).to equal(doc)
    expect(doc.root.element_children.map(&:name)).to eq(%w[keep after])

    src2 = parse("<s><mid/></s>")
    doc.absorb(src2)
    n2 = src2.root.element_children.first
    ret2 = anchor.add_previous_sibling(n2)
    expect(ret2).to equal(n2)
    expect(n2.document).to equal(doc)
    expect(doc.root.element_children.map(&:name)).to eq(%w[mid keep after])

    src3 = parse("<s><lead/></s>")
    doc.absorb(src3)
    n3 = src3.root.element_children.first
    ret3 = doc.root.prepend_child(n3)
    expect(ret3).to equal(n3)
    expect(n3.document).to equal(doc)
    expect(doc.root.element_children.map(&:name)).to eq(%w[lead mid keep after])
  end
end

RSpec.describe "cross-document attach retention is bounded (#784)" do
  def parse(xml)
    Leptris::XML::Document.parse(xml)
  end

  def count_of(klass)
    count = 0
    ObjectSpace.each_object(klass) { count += 1 }
    count
  end

  # CRuby scans the native stack conservatively (#147): overwrite the
  # stale VALUE slots before the sweep so only real retention shows.
  def scribble_stack(depth)
    return 0 if depth.zero?

    x = [depth] * 8
    scribble_stack(depth - 1) + x.sum / 8
  end

  def collect!
    scribble_stack(400)
    3.times { GC.start(full_mark: true, immediate_sweep: true) }
  end

  it "a copy-donor source is collectable after a sibling attach" do
    doc = parse("<r><keep/></r>")
    anchor = doc.root.element_children.first
    collect!
    before = count_of(Leptris::XML::Document)

    20.times do |i|
      src = parse("<s><n#{i}>t</n#{i}></s>")
      node = src.root.element_children.first
      # Warm the wrapper's memos against the SOURCE (the FFI lane
      # seeds @parent here): a rebased wrapper must not keep a
      # source-document wrapper alive through a stale memo value.
      node.parent
      node.children.to_a
      anchor.add_next_sibling(node)
      src = nil
      node = nil
    end
    20.times do |i|
      src = parse("<s><p#{i}>t</p#{i}></s>")
      node = src.root.element_children.first
      node.parent
      node.children.to_a
      anchor.add_previous_sibling(node)
      src = nil
      node = nil
    end
    collect!

    # Before the fix the target pinned every source (40 live
    # documents); now only `doc` (plus at most the conservative-stack
    # residue, one document deep) remains.
    expect(count_of(Leptris::XML::Document) - before).to be <= 2
  end

  it "a copy-donor source is collectable after add_child / append_children" do
    doc = parse("<r/>")
    collect!
    before = count_of(Leptris::XML::Document)

    20.times do |i|
      src = parse("<s><c#{i}>t</c#{i}></s>")
      node = src.root.element_children.first
      node.parent
      node.children.to_a
      doc.root.add_child(node)
      src = nil
      node = nil
    end
    kids = nil
    src_batch = parse("<s><b1/><b2/></s>")
    kids = src_batch.root.element_children.to_a
    kids.each(&:parent)
    doc.root.append_children(kids)
    kids = nil
    src_batch = nil
    collect!

    expect(count_of(Leptris::XML::Document) - before).to be <= 2
  end

  it "a borrowed (absorbed) source stays pinned to the target" do
    doc = parse("<r><keep/></r>")
    anchor = doc.root.element_children.first
    collect!
    before = count_of(Leptris::XML::Document)

    src = parse("<s><sec/></s>")
    doc.absorb(src)
    anchor.add_next_sibling(src.root.element_children.first)
    src = nil
    collect!

    # The move/borrow guarantee: the absorber retains the source
    # while it lives (here: doc + the pinned source).
    expect(count_of(Leptris::XML::Document) - before).to eq(1)
  end
end

RSpec.describe "absorb retention is bounded for copy-donors (#784)" do
  # The bounded release rides the engine's `leptris_document_unabsorb`
  # (leptris/leptris, same wave). On engines without the symbol the
  # source stays anchored for the absorber's life (#1548) — the
  # specs below are gated on the capability, exactly like moxml's
  # NATIVE_DOC_ABSORB probe.
  def unabsorb_face?
    Leptris::XML::FFI.respond_to?(:leptris_document_unabsorb)
  end

  def parse(xml)
    Leptris::XML::Document.parse(xml)
  end

  # Bytes the allocator holds in use — the same reading the #1557
  # release spec uses (macOS malloc_zone_statistics; glibc x86_64
  # mallinfo2; nil elsewhere -> skip).
  module AllocatorStats
    extend ::FFI::Library
    ffi_lib ::FFI::Library::LIBC

    class << self
      attr_accessor :reader
    end

    def self.bytes_in_use
      reader&.call
    end
  end

  begin
    if RUBY_PLATFORM.include?("darwin")
      AllocatorStats.attach_function :malloc_zone_statistics,
                                     %i[pointer pointer], :void
      AllocatorStats.reader = lambda do
        buf = ::FFI::MemoryPointer.new(:uint8, 32)
        AllocatorStats.malloc_zone_statistics(nil, buf)
        buf.get_uint64(8)
      end
    elsif RUBY_PLATFORM.include?("linux") &&
          RbConfig::CONFIG["host_cpu"] == "x86_64"
      AllocatorStats.attach_function :mallinfo2, [:pointer], :void
      AllocatorStats.reader = lambda do
        buf = ::FFI::MemoryPointer.new(:uint8, 80)
        AllocatorStats.mallinfo2(buf)
        buf.get_uint64(56)
      end
    end
  rescue ::FFI::NotFoundError
    AllocatorStats.reader = nil
  end

  FRAG = "<s>" \
         + (1..400).map { |i| %(<item id="i#{i}">value #{i} text</item>) }.join \
         + "</s>"
  CYCLES = 40
  # An unreleased source keeps ~1.5 MB (59 MB over 40 cycles in the
  # #1557 measurement); a released one parks at most a bounded cache
  # entry.
  BOUND = 24 * 1024 * 1024

  # One copy-donor cycle against a long-lived absorber: the source is
  # absorbed, then one node is spliced into a THIRD document — the
  # engine deep-copies into the third (src->absorbed_by != third), so
  # nothing in the ABSORBER's tree references the source pool. Only
  # `doc` survives the call.
  def donor_cycle(doc)
    scratch = parse(FRAG)
    doc.absorb(scratch)
    other = parse("<o/>")
    other.root.add_child(scratch.root.element_children.first)
    nil
  end

  def borrowed_cycle(doc)
    scratch = parse(FRAG)
    doc.absorb(scratch)
    doc.root.add_child(scratch.root.element_children.first)
    nil
  end

  it "releases an absorbed copy-donor source at GC while the absorber lives" do
    skip "engine lacks leptris_document_unabsorb (leptris/leptris)" unless unabsorb_face?
    skip "no allocator in-use reading on #{RUBY_PLATFORM}" unless AllocatorStats.bytes_in_use

    doc = parse("<r/>")
    3.times { donor_cycle(doc) } # per-thread caches park here first
    2.times { GC.start }
    before = AllocatorStats.bytes_in_use
    CYCLES.times { donor_cycle(doc) }
    2.times { GC.start }
    GC.start(full_mark: true, immediate_sweep: true)
    grown = AllocatorStats.bytes_in_use - before

    expect(grown).to be < BOUND
  end

  it "releases an absorbed copy-donor at explicit #free of the source" do
    skip "engine lacks leptris_document_unabsorb (leptris/leptris)" unless unabsorb_face?
    skip "no allocator in-use reading on #{RUBY_PLATFORM}" unless AllocatorStats.bytes_in_use

    doc = parse("<r/>")
    3.times do
      scratch = parse(FRAG)
      doc.absorb(scratch)
      scratch.free
    end
    2.times { GC.start }
    before = AllocatorStats.bytes_in_use
    CYCLES.times do
      scratch = parse(FRAG)
      doc.absorb(scratch)
      scratch.free
    end
    grown = AllocatorStats.bytes_in_use - before

    expect(grown).to be < BOUND
  end

  it "keeps an absorbed source whose nodes were moved (borrow guarantee)" do
    doc = parse("<r/>")
    scratch = parse("<s><sec><p>t</p></sec></s>")
    doc.absorb(scratch)
    sec = scratch.root.element_children.first
    doc.root.add_child(sec)
    scratch = nil
    3.times { GC.start(full_mark: true, immediate_sweep: true) }

    expect(doc.root.to_xml).to include("<sec><p>t</p></sec>")
  end

  it "the borrowed guarantee holds under allocator pressure (no release)" do
    # The reading is nil where neither malloc_zone_statistics nor mallinfo2
    # exists (musl: no mallinfo2) — the same guard the two release specs
    # above carry; without it this example subtracted nil on the musl leg.
    skip "no allocator in-use reading on #{RUBY_PLATFORM}" unless AllocatorStats.bytes_in_use

    doc = parse("<r/>")
    3.times { borrowed_cycle(doc) }
    2.times { GC.start }
    before = AllocatorStats.bytes_in_use
    10.times { borrowed_cycle(doc) }
    2.times { GC.start }
    grown = AllocatorStats.bytes_in_use - before

    # Borrowed pools stay with the absorber: the memory MUST still be
    # held (the tree references it) — the cycle's ~1.5 MB each remain
    # allocated while `doc` lives.
    expect(grown).to be > 1024 * 1024
    expect(doc.root.element_children.size).to eq(13) # 3 warmup + 10 measured
  end
end
