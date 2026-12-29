# frozen_string_literal: true

# Machine-readable binding-face scorecard: Leptris::XML vs Nokogiri on the
# benchmark/leptris_vs_nokogiri.rb fixtures, emitted as a JSON document
# matching the site benchmark schema (leptris.github.io
# src/data/benchmarks/results/xml-ruby.json).
#
#   bundle exec ruby -Ilib benchmark/scorecard.rb          # text table
#   bundle exec ruby -Ilib benchmark/scorecard.rb --json   # JSON document
#
# The nightly .github/workflows/ruby-benchmark.yml runs this on
# ubuntu-latest and macos-15 after `rake compile`, so the rows measure the
# default native-layer path of the pinned engine (leptris-ruby#817).

require "date"
require "json"
require "leptris/xml"
require "nokogiri"

module Scorecard
  SMALL = "<catalog>" +
          (1..10).map { |i| "<book id='#{i}'><title>Book #{i}</title></book>" }.join +
          "</catalog>"

  MEDIUM = ("<catalog version='2.0'>" +
            (1..100).map do |i|
              "<book id='#{i}' lang='en'>" \
              "<title>Book #{i}</title>" \
              "<author id='a#{i}'>Author #{i}</author>" \
              "<price currency='USD'>#{i}.99</price>" \
              "</book>"
            end.join +
            "</catalog>").freeze

  N_PARSE_SMALL = 5_000
  N_PARSE_MEDIUM = 1_000
  N_QUERY = 10_000
  N_TRAVERSE = 2_000
  N_SERIALIZE = 1_000

  def self.time_us(n)
    GC.start
    t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    n.times { yield }
    ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) / n) * 1_000_000
  end

  def self.row(tech, operation, label, leptris_us, nokogiri_us)
    ratio = nokogiri_us / leptris_us
    status = if ratio >= 1.05
               "win"
             elsif ratio >= 0.95
               "parity"
             else
               "loss"
             end
    {
      "tech" => tech,
      "operation" => operation,
      "operation_label" => label,
      "competitor" => "nokogiri",
      "competitor_version" => Nokogiri::VERSION,
      "leptris_value" => leptris_us.round(2),
      "competitor_value" => nokogiri_us.round(2),
      "unit" => "µs",
      "ratio" => ratio.round(2),
      "status" => status
    }
  end

  def self.run
    results = []

    t = time_us(N_PARSE_SMALL) do
      doc = Leptris::XML::Document.parse(SMALL)
      doc.free
    end
    n = time_us(N_PARSE_SMALL) { Nokogiri::XML(SMALL) }
    results << row("xml", "parse-small",
                   "Parse small (#{SMALL.bytesize} B)", t, n)

    t = time_us(N_PARSE_MEDIUM) do
      doc = Leptris::XML::Document.parse(MEDIUM)
      doc.free
    end
    n = time_us(N_PARSE_MEDIUM) { Nokogiri::XML(MEDIUM) }
    results << row("xml", "parse-medium",
                   "Parse medium (#{MEDIUM.bytesize} B)", t, n)

    doc_t = Leptris::XML::Document.parse(MEDIUM)
    doc_n = Nokogiri::XML(MEDIUM)

    t = time_us(N_QUERY) { doc_t.xpath("count(//book)") }
    n = time_us(N_QUERY) { doc_n.xpath("count(//book)") }
    results << row("xpath", "xpath-count", "XPath count(//book)", t, n)

    t = time_us(N_QUERY) { doc_t.xpath("//book") }
    n = time_us(N_QUERY) { doc_n.xpath("//book") }
    results << row("xpath", "xpath-nodeset", "XPath //book (100 nodes)", t, n)

    t = time_us(N_QUERY) { doc_t.xpath("//book[@id='50']") }
    n = time_us(N_QUERY) { doc_n.xpath("//book[@id='50']") }
    results << row("xpath", "xpath-predicate", "XPath //book[@id='50']", t, n)

    t = time_us(N_QUERY) { doc_t.xpath("//book[price > 50]") }
    n = time_us(N_QUERY) { doc_n.xpath("//book[price > 50]") }
    results << row("xpath", "xpath-complex", "XPath //book[price > 50]", t, n)

    t = time_us(N_QUERY) { doc_t.xpath("//author | //title") }
    n = time_us(N_QUERY) { doc_n.xpath("//author | //title") }
    results << row("xpath", "xpath-union", "XPath //author | //title", t, n)

    t = time_us(N_TRAVERSE) { doc_t.root.traverse { |node| node.name } }
    n = time_us(N_TRAVERSE) { doc_n.root.traverse { |node| node.name } }
    results << row("xml", "traverse", "Tree traversal (root.traverse)", t, n)

    t = time_us(N_SERIALIZE) { doc_t.to_xml }
    n = time_us(N_SERIALIZE) { doc_n.to_xml }
    results << row("xml", "serialize", "Serialize (Document#to_xml)", t, n)

    doc_t.free
    results
  end

  def self.document(results)
    {
      "schema_version" => 1,
      "id" => "xml-ruby-#{Date.today}",
      "language" => "ruby",
      "subject" => {
        "name" => "leptris",
        "version" => "#{Leptris::VERSION} (gem, lockstep with libleptris #{Leptris::XML::FFI.leptris_version})"
      },
      "harness" => {
        "label" => "benchmark/scorecard.rb — leptris_vs_nokogiri.rb fixtures, mean per iteration",
        "url" => "https://github.com/leptris/leptris-ruby/blob/main/benchmark/scorecard.rb"
      },
      "machine" => "#{RUBY_PLATFORM}; Ruby #{RUBY_VERSION}",
      "date" => Date.today.to_s,
      "stat" => "mean per iteration (µs)",
      "results" => results
    }
  end

  def self.print_table(results)
    printf "%-28s %10s %10s %8s %s\n",
           "row", "leptris µs", "nokogiri µs", "ratio", "status"
    results.each do |r|
      printf "%-28s %10.2f %10.2f %7.2fx %s\n",
             r["operation"], r["leptris_value"], r["competitor_value"],
             r["ratio"], r["status"]
    end
    puts
    puts "leptris-ruby #{Leptris::VERSION} / libleptris #{Leptris::XML::FFI.leptris_version} " \
         "/ nokogiri #{Nokogiri::VERSION} / ruby #{RUBY_VERSION} on #{RUBY_PLATFORM}"
  end
end

results = Scorecard.run
if ARGV.include?("--json")
  puts JSON.pretty_generate(Scorecard.document(results))
else
  Scorecard.print_table(results)
end
