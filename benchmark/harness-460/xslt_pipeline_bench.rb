# frozen_string_literal: true

# Build→transform row (TODO.SOTA B3): construct a 250-record
# document, run an XSLT 1.0 transform over it. CPU-time medians, 31
# interleaved reps. Both engines ship an XSLT engine (moxml
# XSLT_SUPPORTED: leptris, nokogiri).
require "nokogiri"
require "moxml"

Moxml.configure { |c| c.adapter = :leptris }

RECORDS = 250
REPS = 31
STYLESHEET = <<~XSL
  <xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
    <xsl:template match="/records">
      <report><xsl:apply-templates select="record[@score &gt; '100']"/></report>
    </xsl:template>
    <xsl:template match="record">
      <entry id="{@id}"><xsl:value-of select="title"/></entry>
    </xsl:template>
  </xsl:stylesheet>
XSL

def make_doc_xml
  doc = Nokogiri::XML::Document.new
  root = Nokogiri::XML::Node.new("records", doc)
  doc.root = root
  RECORDS.times do |i|
    rec = Nokogiri::XML::Node.new("record", doc)
    rec["id"] = i.to_s
    el = Nokogiri::XML::Node.new("title", doc)
    el.content = "Record number #{i}"
    rec.add_child(el)
    sc = Nokogiri::XML::Node.new("score", doc)
    sc.content = (i * 7).to_s
    rec.add_child(sc)
    root.add_child(rec)
  end
  doc.to_xml(save_with: Nokogiri::XML::Node::SaveOptions::AS_XML |
                        Nokogiri::XML::Node::SaveOptions::NO_DECLARATION)
end

DOC_XML = make_doc_xml

# The adapter's XSLT faces are module-level: compile from the sheet
# source, apply to the native document, serialize the result string.
def transform_moxml(xml)
  adapter = Moxml::Adapter::Leptris
  ctx = Moxml.new(:leptris)
  doc = ctx.parse(xml)
  sheet = adapter.xslt_compile(STYLESHEET)
  adapter.xslt_apply_string(sheet, doc.native, nil)
end

def transform_nokogiri(xml)
  doc = Nokogiri::XML(xml)
  xsl = Nokogiri::XSLT(STYLESHEET)
  xsl.transform(doc).to_xml
end

begin
  mo = transform_moxml(DOC_XML)
  ng = transform_nokogiri(DOC_XML)
  puts format("sanity: moxml %d bytes, nokogiri %d bytes",
              mo.bytesize, ng.bytesize)
rescue StandardError => e
  warn "transform probe failed: #{e.class}: #{e.message}"
  exit 2
end

mo_times = []
ng_times = []
REPS.times do |i|
  order = i.even? ? %i[mo ng] : %i[ng mo]
  order.each do |which|
    t0 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
    which == :mo ? transform_moxml(DOC_XML) : transform_nokogiri(DOC_XML)
    dt = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - t0
    which == :mo ? mo_times << dt : ng_times << dt
  end
end

med = ->(a) { a.sort[a.size / 2] }
mo_med = med.call(mo_times)
ng_med = med.call(ng_times)
puts format("xslt moxml    %8.3f ms", mo_med * 1000)
puts format("xslt nokogiri %8.3f ms", ng_med * 1000)
puts format("ratio moxml/nokogiri = %.3fx", mo_med / ng_med)
