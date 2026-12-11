# frozen_string_literal: true

# Build-row harness: construct the 250-record document through each
# library's element-creation + append API, then serialize. CPU-time
# medians, 31 interleaved reps.
require "nokogiri"
require "moxml"

Moxml.configure { |c| c.adapter = :leptris }

RECORDS = 250
REPS = 31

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

def build_nokogiri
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

mo = build_moxml
ng = build_nokogiri
puts format("sanity: moxml %d bytes, nokogiri %d bytes",
            mo.to_xml.bytesize, ng.to_xml.bytesize)

mo_times = []
ng_times = []
REPS.times do |i|
  if i.even?
    t0 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
    build_moxml
    mo_times << Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - t0
    t0 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
    build_nokogiri
    ng_times << Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - t0
  else
    t0 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
    build_nokogiri
    ng_times << Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - t0
    t0 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
    build_moxml
    mo_times << Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - t0
  end
end

med = ->(a) { a.sort[a.size / 2] }
mo_med = med.call(mo_times)
ng_med = med.call(ng_times)
nodes = RECORDS * 5 # root + record + 4 children
puts format("build moxml    %8.3f ms (%5d ns/node)", mo_med * 1000, (mo_med / nodes * 1e9).round)
puts format("build nokogiri %8.3f ms (%5d ns/node)", ng_med * 1000, (ng_med / nodes * 1e9).round)
puts format("ratio moxml/nokogiri = %.3fx", mo_med / ng_med)
