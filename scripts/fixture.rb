#!/usr/bin/ruby
# New directory only. Deterministic APFS fixture, no resource forks.
require "find"
root = ARGV.fetch(0)
Dir.mkdir(root, 0700)
100.times do |branch|
  path = "#{root}/branch-#{branch}"
  Dir.mkdir(path)
  500.times do |i|
    File.binwrite("#{path}/item-#{i}", "x" * ((branch * 31 + i) % 512))
  end
end
File.link("#{root}/branch-99/item-99", "#{root}/.linked")
File.symlink(".", "#{root}/loop")
File.open("#{root}/sparse", "wb") { |f| f.truncate(1 << 30) }

seen = {}
entries = allocated = logical = 0
Find.find(root) do |path|
  next if path == root
  entries += 1
  item = File.lstat(path)
  next unless item.file?
  next if seen[item.ino]
  seen[item.ino] = true
  allocated += item.blocks * 512
  logical += item.size
end
puts "entries=#{entries} unique=#{seen.length} allocated=#{allocated} logical=#{logical}"
