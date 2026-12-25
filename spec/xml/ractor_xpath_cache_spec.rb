# frozen_string_literal: true

require "spec_helper"

# leptris-ruby#757: a worker Ractor segfaulted inside
# leptris_xpath_compiled_eval while relaton computed document order
# (metanorma GB corpus compile, 3 workers, ~39 documents in; Ruby
# 4.0.10, leptris 1.10.11.0). Two engine defects sat in the
# process-wide XPath AST/bytecode cache, both only reachable with
# parallel workers:
#
#   1. an XSLT transform claimed the cache for its thread and skipped
#      the mutex — sound with ONE transform thread, a data race with
#      parallel workers (metanorma runs XSLT in every worker while
#      relaton runs plain compiled XPath);
#   2. the compiled-eval path stored its freshly compiled bytecode
#      before running it; a concurrent eviction of the pinned entry
#      freed it under the VM frame.
#
# The engine fix (v1.10.13) locks every cache access and runs before
# storing. The crash was probabilistic, so this spec drives the same
# shape hard: four workers, each compiling more expressions than the
# cache has slots (16), alternating transforms and compiled
# document-order evaluations; every answer is checked.
#
# Ruby >= 4.0 only: CRuby < 4.0 crashes in the GC when a worker
# Ractor collects objects that carry finalizers (ObjectSpace.
# define_finalizer / FFI::AutoPointer) — "[BUG] FL_FINALIZE flag is
# set, but finalizers are not found", "double free or corruption", or
# a hang. It reproduces with plain Ruby (no leptris, no ffi):
#
#   workers = 4.times.map do
#     Ractor.new do
#       150.times do |i|
#         o = Object.new
#         ObjectSpace.define_finalizer(o, proc {})
#         GC.start if (i % 50) == 49
#       end
#       :ok
#     end
#   end
#   workers.each(&:take)   # aborts on 3.3/3.4, clean on 4.0+
#
# The cache fix is version-independent; this stress spec runs where
# the runtime's Ractor GC is sound.
RSpec.describe "Ractor support: the XPath AST cache under parallel workers",
  if: defined?(Ractor) && RUBY_VERSION >= "4.0" &&
      !(RUBY_PLATFORM == "aarch64-mingw-ucrt" &&
        !defined?(Ractor.shareable_proc)) do
  before(:all) do
    Leptris::XML.parse("<warm/>")
    [
      Leptris::XML::XSLT, Leptris::XML::XPath, Leptris::XML::Document,
      Leptris::XML::FFI, Leptris::XML::EvaluationContext
    ].each(&:to_s)
  end

  DOC = '<r><item id="1">a</item><item id="2">b</item><item id="3">c</item></r>'.freeze
  SHEET = %(<xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0"><xsl:template match="/"><out><xsl:for-each select="//item"><e><xsl:value-of select="@id"/></e></xsl:for-each></out></xsl:template></xsl:stylesheet>).freeze

  def worker_expressions(worker)
    # 32 distinct expressions per worker — twice the cache's slot
    # count, so every round evicts. Each answers the three items.
    Array.new(32) do |i|
      "//item[position() <= #{(i % 4) + 3} and @id != 'x#{worker}-#{i}']".freeze
    end
  end

  def cache_worker(worker, sheet, doc, expressions, rounds)
    Ractor.new([worker, sheet, doc, expressions, rounds]) do |w, sh, dx, ex, n|
      xslt = w.even? ? Leptris::XML::XSLT.parse(sh) : nil
      compiled = ex.map { |e| Leptris::XML::XPath.compile(e) }
      ok = true
      n.times do |i|
        document = Leptris::XML::Document.parse(dx)
        if xslt
          ok &&= xslt.apply_to(document).to_xml.include?("<e>3</e>")
        end
        ok &&= compiled[i % compiled.size].eval(document).length == 3
        # GC-owned lifetimes, the ractor_spec pattern: no explicit
        # Document#free inside a worker (leptris-ruby#761 tracks the
        # explicit-free shape). Collect every 50 rounds so the result
        # and document wrappers are finalized on this ractor's thread
        # while the other workers keep evaluating.
        GC.start if (i % 50) == 49
        break unless ok
      end
      ok
    end
  end

  it "runs transforms and compiled document-order evaluations in parallel without crashing" do
    workers = 4.times.map do |w|
      cache_worker(w, SHEET, DOC,
                   Ractor.make_shareable(worker_expressions(w)), 150)
    end
    expect(workers.map(&:value)).to all(be(true))
  end

  it "keeps compiled evaluations correct across concurrent cache evictions" do
    shared = Ractor.make_shareable(worker_expressions(0))
    workers = 4.times.map { cache_worker(1, SHEET, DOC, shared, 300) }
    expect(workers.map(&:value)).to all(be(true))
  end
end
