# frozen_string_literal: true

# leptris-ruby#460 acceptance micro-targets: wrapper-level reads
# through the memo chain, COLD memo per read (memo-busted).
require "moxml"

Moxml.configure { |config| config.adapter = :leptris }

XML_SRC = "<r><item id=\"1\">value one</item><item id=\"2\">value two</item></r>"
doc = Moxml.parse(XML_SRC)
root = doc.root
item = root.children.first
item_text = item.children.first

LOOPS = 2_000_000

# element name read — cold memo (bust @name each iter)
el = item
t0 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
LOOPS.times do
  el.remove_instance_variable(:@name) if el.instance_variable_defined?(:@name)
  el.name
end
t1 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
puts format("element#name  (cold memo): %4d ns/call", ((t1 - t0) / LOOPS * 1e9).round)

# text read on a text wrapper — cold memo
tx = item_text
t0 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
LOOPS.times do
  tx.remove_instance_variable(:@content) if tx.instance_variable_defined?(:@content)
  tx.content
end
t1 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
puts format("text#content  (cold memo): %4d ns/call", ((t1 - t0) / LOOPS * 1e9).round)

# element text read — gen-gated memo (cold @text)
el2 = item
t0 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
LOOPS.times do
  el2.remove_instance_variable(:@text) if el2.instance_variable_defined?(:@text)
  el2.text
end
t1 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
puts format("element#text  (cold memo): %4d ns/call", ((t1 - t0) / LOOPS * 1e9).round)

# warm-memo baselines for contrast
t0 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
LOOPS.times { el.name }
t1 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
puts format("element#name  (warm memo): %4d ns/call", ((t1 - t0) / LOOPS * 1e9).round)

# raw native dispatch for reference
nn = el.native
nn_name = Leptris::XML::NativeNode.instance_method(:name)
t0 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
LOOPS.times { nn_name.bind_call(nn) }
t1 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
puts format("native bind_call name    : %4d ns/call", ((t1 - t0) / LOOPS * 1e9).round)

t0 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
LOOPS.times { nn.name }
t1 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
puts format("native plain name        : %4d ns/call", ((t1 - t0) / LOOPS * 1e9).round)
