# frozen_string_literal: true

# Class + site census of the RESIDUAL (non-wrapper) allocations:
# precomputed-data build, GC disabled across the traced pass.
# Usage: ruby -I <checkout>/lib residual_census.rb

require "objspace"
require "moxml"

Moxml.configure { |c| c.adapter = :leptris }

RECORDS = 250
NAME_KEYS = %w[title date author score].freeze
DATA = Array.new(RECORDS) do |i|
  [i.to_s,
   ["Record number #{i}", "2026-10-#{(i % 28) + 1}", "Author #{i}", (i * 7).to_s]]
end.freeze

def build
  ctx = Moxml.new(:leptris)
  doc = ctx.create_document
  root = doc.create_element("records")
  doc.root = root
  RECORDS.times do |i|
    id, vals = DATA[i]
    rec = doc.create_element("record")
    rec["id"] = id
    NAME_KEYS.each_with_index do |k, j|
      el = doc.create_element(k)
      el.text = vals[j]
      rec.add_child(el)
    end
    root.add_child(rec)
  end
  doc
end

3.times { build }
GC.start

GC.disable
ObjectSpace.trace_object_allocations_start
build
ObjectSpace.trace_object_allocations_stop

counts = Hash.new(0)
sites  = Hash.new(0)
ObjectSpace.each_object do |obj|
  next unless ObjectSpace.allocation_generation(obj)
  k = obj.class.to_s
  counts[k] += 1
  sf = ObjectSpace.allocation_sourcefile(obj)
  next unless sf
  sites["#{sf}:#{ObjectSpace.allocation_sourceline(obj)} #{k}"] += 1
end
GC.enable

nodes = RECORDS * 5 + 1
puts "== residual census (precomputed data) =="
counts.sort_by { |_, v| -v }.each { |k, v| puts format("  %-40s %6d (%.3f/node)", k, v, v.to_f / nodes) }
puts "sites:"
sites.sort_by { |_, v| -v }.first(20).each { |s, v| puts format("  %6d  %s", v, s) }
