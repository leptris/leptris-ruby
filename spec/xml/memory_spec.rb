# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Memory hygiene", if: RUBY_ENGINE == "ruby" do
  # leptris-ruby#147 part 1: the last-walked document survives GC
  # because CRuby conservatively scans the native machine stack —
  # stale VALUEs from the last children/fetch C call pin exactly
  # the last-touched cluster. Overwriting those stack slots (deep
  # recursion) releases it. This spec pins residue-not-retention;
  # a plain "collects after GC" assertion would be flaky by design.
  def scribble_stack(n)
    return 0 if n.zero?
    x = [n] * 8
    scribble_stack(n - 1) + x.sum / 8
  end

  it "releases the last-walked document once the native stack is overwritten" do
    20.times do |i|
      n = i == 19 ? 5 : 50
      doc = described_module::Document.parse(
        %(<r>#{Array.new(n) { "<e/>" }.join}</r>))
      doc.root.children.each { |k| k.children.to_a }
    end
    3.times { GC.start }
    # Bounded to the last-walked documents, never growing with the
    # loop: the conservative stack pins the last cluster(s) on some
    # platforms and releases them outright on others (macOS runners).
    # The loop's final two documents are the 50-element one (i=18:
    # root + 50 <e/> = 51) and the trailing 5-element one (i=19:
    # root + 5 <e/> = 6). Windows Ruby 4.0 pinned BOTH trailing
    # clusters (51 + 6 = 57) while the other 18 documents were
    # released — the residue-not-retention invariant holds; allow
    # both trailing clusters.
    expect(count_elements).to be <= 51 + 6

    # Same-depth C activity overwrites the stale native slots
    # deterministically (the mechanism the standalone repro shows
    # with deep Ruby recursion; under rspec the framework's own C
    # frames sit deeper, so scribble at the leptris C depth).
    5.times do
      doc = described_module::Document.parse("<r><e/><e/></r>")
      doc.root.children.to_a
    end
    3.times { GC.start }
    # The original 50-element cluster is RELEASED; what remains is
    # at most the last dummy document's own three elements (root +
    # two <e/>) — the same conservative-stack residue, one doc
    # deep, never growing. Platforms without the pin (macOS
    # runners, Ruby 4.0) release that too: 0.
    expect(count_elements).to be <= 3
  end

  # leptris-ruby#778 — document release at GC, both halves of it.
  #
  # The BINDING half has always been right: `dh_free` runs for every
  # collected `@doc_handle` and calls `leptris_document_free` (traced
  # 1:1 against parses on Ruby 4.0.7; one engine allocation and one
  # free per document through the public allocator hooks, live bytes
  # back at 0 after every round). What grew was RSS, and it grew
  # because the engine handed each document's arena span (~167 KB for
  # a 1.2 KB document, ~100x its input) back to libc whenever its
  # recycle tiers could not park it — a batch drop overruns them
  # (8 small spans per thread, 4 blocks process-wide), and libc keeps
  # freed 48KB+ spans resident without reusing them. A plain
  # malloc/free loop of the same shape reproduces it with no leptris
  # in the process at all. Fixed in the engine: document-scale spans
  # are taken anonymous-mmap and the ones that cannot be parked are
  # munmapped, so RSS follows the live document set.
  describe "collected documents" do
    # ~1.2 KB, 100 elements — the issue's shape.
    def drop_xml
      "<root>#{"<p>hello <b>world</b></p>" * 50}</root>"
    end

    def drop_batch
      200.times { described_module::Document.parse(drop_xml) }
      3.times { GC.start(full_mark: true, immediate_sweep: true) }
    end

    it "leaves no wrapper, lifetime handle or engine document behind" do
      drop_batch
      # One document deep at most, for the same reason as the spec
      # above (the conservative stack can pin the last-touched cluster).
      expect(count_of(described_module::Document)).to be <= 2
      expect(count_of(described_module::DocHandle)).to be <= 2
    end

    it "returns the dropped documents' pages to the OS" do
      # The RSS half is the engine's contract, and the engine this gem
      # pins decides it: 1.10.16 and earlier hand unparkable document
      # spans to libc (leptris-ruby#778), so the reading would only
      # re-measure the known defect.
      engine = Gem::Version.new(Leptris::VERSION.split(".")[0, 3].join("."))
      if engine <= Gem::Version.new("1.10.16")
        skip "engine #{engine} keeps dropped documents' spans resident " \
             "(#778 — fixed in the engine, rides the next engine pin)"
      end

      2.times { drop_batch } # the recycle tiers fill; the allocator settles
      base = rss_kb
      6.times { drop_batch } # 200 dropped documents per round
      expect(rss_kb - base).to be < 8 * 1024 # 8 MB over the whole run
    end
  end

  private

  def rss_kb
    `ps -o rss= -p #{Process.pid}`.to_i
  end

  def described_module
    ::Leptris::XML
  end

  def count_elements
    count_of(::Leptris::XML::Element)
  end

  def count_of(klass)
    count = 0
    ObjectSpace.each_object(klass) { count += 1 }
    count
  end
end
