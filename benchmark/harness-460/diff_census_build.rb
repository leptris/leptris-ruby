# frozen_string_literal: true

# Differential allocation census v2: GC.stat total_allocated_objects
# delta per build variant. The `precomp` variant hoists EVERY string
# and hash out of the loop, so its delta is pure moxml allocation.
# Usage: ruby -I <checkout>/lib diff_census_build.rb

require "moxml"

Moxml.configure { |c| c.adapter = :leptris }

RECORDS = 250

NAME_KEYS = %w[title date author score].freeze

# Precompute all per-record data outside the measured loop.
DATA = Array.new(RECORDS) do |i|
  [i.to_s,
   ["Record number #{i}", "2026-10-#{(i % 28) + 1}", "Author #{i}", (i * 7).to_s]]
end.freeze

def build(variant)
  ctx = Moxml.new(:leptris)
  doc = ctx.create_document
  root = doc.create_element("records")
  doc.root = root
  RECORDS.times do |i|
    id, vals = DATA[i]
    rec = doc.create_element("record")
    rec["id"] = id unless variant == :no_attr || variant == :mint || variant == :mint_text || variant == :mint_attach
    NAME_KEYS.each_with_index do |k, j|
      el = doc.create_element(k)
      el.text = vals[j] unless variant == :no_text || variant == :mint || variant == :mint_attach
      rec.add_child(el) unless variant == :no_attach || variant == :mint
    end
    root.add_child(rec) unless variant == :no_attach || variant == :mint
  end
  doc
end

def measure(variant)
  5.times { build(variant) }
  GC.start
  before = GC.stat(:total_allocated_objects)
  5.times { build(variant) }
  after = GC.stat(:total_allocated_objects)
  (after - before) / 5
end

variants = %i[full no_attr no_text no_attach mint mint_attach mint_text]
results = variants.to_h { |v| [v, measure(v)] }
nodes = RECORDS * 5
puts format("%-12s %8s %8s", "variant", "objs/bld", "per-op")
variants.each do |v|
  puts format("%-12s %8d %8.3f", v, results[v], results[v].to_f / nodes)
end
puts
f = results[:full]
puts "attr write face (full - no_attr, incl its data str)   = #{f - results[:no_attr]}"
puts "text write face (full - no_text)                      = #{f - results[:no_text]}"
puts "attach face    (full - no_attach)                     = #{f - results[:no_attach]}"
puts "mint only      (1250 mints + doc root)                = #{results[:mint]}  => #{(results[:mint].to_f / 1251).round(3)}/mint"
puts "mint+attach    (+1250 attaches)                       = #{results[:mint_attach]}"
puts "mint+text      (+1000 text writes)                    = #{results[:mint_text]}"
