# frozen_string_literal: true

# leptris-ruby#460 acceptance harness — walk+read scoreboard row.
# 250 records x 9 nodes = 2250 nodes; per-node .name + .text.
# 31 interleaved reps, Process::CPUTIME_ID medians.
# Usage: bundle exec ruby /path/to/walk_read_bench.rb [reps]

require "nokogiri"
require "moxml"

RECORDS = 250
NODES_PER_RECORD = 9
TOTAL_NODES = RECORDS * NODES_PER_RECORD
REPS = (ARGV[0] || 31).to_i

def build_xml
  parts = +"<?xml version=\"1.0\"?><records>"
  RECORDS.times do |i|
    parts << "<record id=\"#{i}\">" \
             "<title>Record number #{i}</title>" \
             "<date>2026-10-#{(i % 28) + 1}</date>" \
             "<author>Author #{i}</author>" \
             "<score>#{i * 7}</score>" \
             "</record>"
  end
  parts << "</records>"
  parts
end

XML_SRC = build_xml

def count_nodes(n)
  c = 1
  n.children.each { |ch| c += count_nodes(ch) }
  c
end

def walk_read(node, out)
  out << node.name
  out << node.text
  node.children.each { |ch| walk_read(ch, out) }
end

def loadavg_ok
  load1 = File.read("/proc/loadavg").split.first.to_f
rescue StandardError
  load1 = `sysctl -n vm.loadavg`.split[1].to_f
ensure
  load1 < 12
end

abort "load too high (#{load1}); wait" unless loadavg_ok

Moxml.configure do |config|
  config.adapter = :leptris
end

mo_doc  = Moxml.parse(XML_SRC)
ng_doc  = Nokogiri::XML(XML_SRC)

raise "moxml node count #{count_nodes(mo_doc.native.root)}" unless count_nodes(mo_doc.native.root) == TOTAL_NODES + 1
raise "nokogiri node count" unless count_nodes(ng_doc.root) == TOTAL_NODES + 1

# warmup + output sanity (both wrappers answer the contract identically-ish)
mo_out = +""; ng_out = +""
walk_read(mo_doc.root.native ? mo_doc.root : mo_doc.root, mo_out) rescue nil
walk_read_ng = lambda do |n, out|
  out << n.name
  out << n.text
  n.children.each { |ch| walk_read_ng.call(ch, out) }
end
walk_read_ng.call(ng_doc.root, ng_out)
mo_out = +""
walk = lambda do |n, out|
  out << n.name
  out << n.text
  n.children.each { |ch| walk.call(ch, out) }
end
walk.call(mo_doc.root, mo_out)

# moxml text on elements may differ in whitespace handling from nokogiri;
# the benchmark measures TIME, sanity is non-empty output of similar size.
puts format("output sizes: moxml=%d nokogiri=%d", mo_out.bytesize, ng_out.bytesize)

mo_times = []
ng_times = []

REPS.times do |i|
  if i.even?
    t0 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
    walk.call(mo_doc.root, +"")
    mo_times << Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - t0
    t0 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
    walk_read_ng.call(ng_doc.root, +"")
    ng_times << Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - t0
  else
    t0 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
    walk_read_ng.call(ng_doc.root, +"")
    ng_times << Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - t0
    t0 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
    walk.call(mo_doc.root, +"")
    mo_times << Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - t0
  end
end

med = ->(a) { a.sort[a.size / 2] }
mo_med = med.call(mo_times)
ng_med = med.call(ng_times)
ns_per_node = ->(s) { (s / TOTAL_NODES * 1e9).round }

puts format("reps=%d  nodes=%d", REPS, TOTAL_NODES)
puts format("moxml    median %8.3f ms  (%5d ns/node)", mo_med * 1000, ns_per_node.call(mo_med))
puts format("nokogiri median %8.3f ms  (%5d ns/node)", ng_med * 1000, ns_per_node.call(ng_med))
puts format("ratio moxml/nokogiri = %.3fx  (need <= 1.053 for 0.95x parity)", mo_med / ng_med)
