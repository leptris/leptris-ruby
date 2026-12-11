# frozen_string_literal: true

# GC-run census: minor/major GC count and malloc deltas per build,
# one library per process. Usage:
#   ruby -I <checkout>/lib gc_runs_build.rb moxml|nokogiri

require "moxml" if ARGV[0] == "moxml"
require "nokogiri" unless ARGV[0] == "moxml"

which = ARGV[0]
RECORDS = 250

if which == "moxml"
  Moxml.configure { |c| c.adapter = :leptris }

  def build
    ctx = Moxml.new(:leptris)
    doc = ctx.create_document
    root = doc.create_element("records")
    doc.root = root
    RECORDS.times do |i|
      rec = doc.create_element("record")
      rec["id"] = i.to_s
      { "title" => "Record number #{i}",
        "date" => "2026-10-#{(i % 28) + 1}",
        "author" => "Author #{i}",
        "score" => (i * 7).to_s }.each do |k, v|
        el = doc.create_element(k)
        el.text = v
        rec.add_child(el)
      end
      root.add_child(rec)
    end
    doc
  end
else
  def build
    doc = Nokogiri::XML::Document.new
    root = Nokogiri::XML::Node.new("records", doc)
    doc.root = root
    RECORDS.times do |i|
      rec = Nokogiri::XML::Node.new("record", doc)
      rec["id"] = i.to_s
      { "title" => "Record number #{i}",
        "date" => "2026-10-#{(i % 28) + 1}",
        "author" => "Author #{i}",
        "score" => (i * 7).to_s }.each do |k, v|
        el = Nokogiri::XML::Node.new(k, doc)
        el.content = v
        rec.add_child(el)
      end
      root.add_child(rec)
    end
    doc
  end
end

5.times { build }
GC.start
objs0 = GC.stat(:total_allocated_objects)
min0 = GC.stat(:minor_gc_count)
maj0 = GC.stat(:major_gc_count)
mal0 = GC.stat(:malloc_increase_bytes)
REPS = 31
REPS.times { build }
objs1 = GC.stat(:total_allocated_objects)
min1 = GC.stat(:minor_gc_count)
maj1 = GC.stat(:major_gc_count)

puts format("%-9s objs/build=%5d minor/build=%.2f major/build=%.2f",
            which, (objs1 - objs0) / REPS,
            (min1 - min0).fdiv(REPS), (maj1 - maj0).fdiv(REPS))
