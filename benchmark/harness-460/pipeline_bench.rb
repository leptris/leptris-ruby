# frozen_string_literal: true

# Whole-pipeline row (TODO.SOTA B3): parse -> query -> serialize in
# one measured pass, the shape applications actually run. CPU-time
# medians, 31 interleaved reps, same document and same query on both
# sides.
require "nokogiri"
require "moxml"

Moxml.configure { |c| c.adapter = :leptris }

RECORDS = 250
REPS = 31
QUERY = "//record[@id='42']/title"

# One canonical document, identical bytes on both sides.
def make_xml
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
  doc.to_xml
end

XML = make_xml

def pipeline_moxml(xml)
  ctx = Moxml.new(:leptris)
  doc = ctx.parse(xml)
  title = doc.xpath(QUERY).first.text
  out = doc.to_xml
  [title, out]
end

def pipeline_nokogiri(xml)
  doc = Nokogiri::XML(xml)
  title = doc.xpath(QUERY).first.text
  opts = Nokogiri::XML::Node::SaveOptions::AS_XML |
         Nokogiri::XML::Node::SaveOptions::NO_DECLARATION
  out = doc.to_xml(save_with: opts)
  [title, out]
end

mo_probe = pipeline_moxml(XML)
ng_probe = pipeline_nokogiri(XML)
# Byte-identical serialization is the A6 differential corpus's gate;
# this row only needs both sides doing the same work (query value
# pinned, output sizes within the known 0.1% formatting delta).
raise "pipeline mismatch" unless mo_probe[0] == ng_probe[0]
delta = (mo_probe[1].bytesize - ng_probe[1].bytesize).abs
raise "pipeline size gap #{delta}" if delta > ng_probe[1].bytesize / 100

mo_times = []
ng_times = []
REPS.times do |i|
  order = i.even? ? %i[mo ng] : %i[ng mo]
  order.each do |which|
    t0 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
    which == :mo ? pipeline_moxml(XML) : pipeline_nokogiri(XML)
    dt = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - t0
    which == :mo ? mo_times << dt : ng_times << dt
  end
end

med = ->(a) { a.sort[a.size / 2] }
mo_med = med.call(mo_times)
ng_med = med.call(ng_times)
puts format("pipeline moxml    %8.3f ms", mo_med * 1000)
puts format("pipeline nokogiri %8.3f ms", ng_med * 1000)
puts format("ratio moxml/nokogiri = %.3fx", mo_med / ng_med)
