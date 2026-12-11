# frozen_string_literal: true

# First-touch cold-memo reads over many nodes — no ivar-busting
# overhead; each node is read exactly once (the walk+read shape).
require "moxml"

Moxml.configure { |c| c.adapter = :leptris }

N = 200_000
xml = +(+"<r>")
N.times { |i| xml << "<i x=\"#{i}\">t#{i}</i>" }
xml << "</r>"

doc = Moxml.parse(xml)
root = doc.root

LOOPS = 5
LOOPS.times do
  # element name, first touch: fresh doc per loop? Parsing is the
  # expensive part — instead iterate the SAME tree but fresh
  # wrappers via re-parse excluded... use separate docs per loop,
  # parse cost excluded from the timed region.
  d = Moxml.parse(xml)
  els = d.root.children
  t0 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
  total = 0
  els.each { |e| total += e.name.bytesize }
  t1 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
  puts format("element#name first-touch : %4d ns/node", ((t1 - t0) / N * 1e9).round)

  t0 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
  total = 0
  els.each { |e| total += e.children.first.content.bytesize }
  t1 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
  puts format("text#content first-touch : %4d ns/node", ((t1 - t0) / N * 1e9).round)

  # walk+read combined (name+text+children iteration)
  t0 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
  walk = 0
  d.root.children.each do |e|
    walk += e.name.bytesize
    walk += e.children.first.content.bytesize
  end
  t1 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
  puts format("name+content first-touch : %4d ns/node", ((t1 - t0) / N * 1e9).round)
end
