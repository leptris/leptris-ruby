# frozen_string_literal: true

# Allocation census for one build_moxml pass.
# GC is disabled across the traced build so no transient is reaped:
# generation-checked each_object then sees EVERY allocated object.
# Usage: ruby -I <checkout>/lib census_build.rb [label]

require "objspace"
require "moxml"

Moxml.configure { |c| c.adapter = :leptris }

RECORDS = 250

def build_moxml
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

label = ARGV[0] || "checkout"

5.times { build_moxml } # warmup: code paths, caches, method tables
GC.start

gc0 = GC.stat
alloc0 = GC.stat(:total_allocated_objects)
build_moxml
alloc1 = GC.stat(:total_allocated_objects)

counts = Hash.new(0)
sites  = Hash.new(0)

GC.disable
ObjectSpace.trace_object_allocations_start
build_moxml
ObjectSpace.trace_object_allocations_stop

ObjectSpace.each_object do |obj|
  next unless ObjectSpace.allocation_generation(obj)
  k = obj.class
  counts[k] += 1
  if k == String || k == Array || k == Hash
    sf = ObjectSpace.allocation_sourcefile(obj)
    next unless sf
    sites["#{sf}:#{ObjectSpace.allocation_sourceline(obj)} #{k}"] += 1
  end
end
GC.enable

delta = alloc1 - alloc0
nodes = RECORDS * 5
puts "== census #{label} =="
puts "total_allocated_objects / build: #{delta}  (#{(delta.to_f / nodes).round(1)}/node)"
counts.sort_by { |_, v| -v }.first(14).each do |k, v|
  puts format("  %-28s %8d  (%.2f/node)", k, v, v.to_f / nodes)
end
puts "top String/Array/Hash allocation sites (traced build):"
sites.sort_by { |_, v| -v }.first(25).each do |s, v|
  puts format("  %8d  %s", v, s)
end
g = GC.stat
puts "gc: minor_delta=#{g[:minor_gc_count] - gc0[:minor_gc_count]} major_delta=#{g[:major_gc_count] - gc0[:major_gc_count]}"
