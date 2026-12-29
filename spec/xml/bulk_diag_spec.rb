# frozen_string_literal: true

require "spec_helper"

# TEMPORARY diagnostic for the Windows allocation-gate failures on #813.
RSpec.describe "DIAG bulk_xpath windows" do
  it "reports the bulk path state" do
    doc = Leptris::XML.parse("<r>" + "<item id='i'>v</item>" * 400 + "</r>")
    ptr = Leptris::XML::FFI.leptris_xpath_eval(doc.c_ptr, nil, "//item")
    cnt = Leptris::XML::FFI.leptris_xpath_result_count(ptr)
    kinds = (0...cnt).map do |i|
      Leptris::XML::FFI.leptris_xpath_result_node_kind(ptr, i)
    end.tally
    bulk = Leptris::XML::Native.bulk_xpath(doc, ptr.address)
    info = {
      cnt: cnt,
      kinds: kinds,
      bulk_nil: bulk.nil?,
      bulk_len: bulk && bulk.length,
      bulk_first: bulk && bulk.first.class.name,
      sentinel: bulk && bulk.count { |x| x.equal?(Leptris::XML::Native) },
      nf: !defined?(Leptris::XML::NATIVE_FAST).nil?
    }
    Leptris::XML::FFI.leptris_xpath_result_free(ptr)
    raise info.inspect
  end
end
