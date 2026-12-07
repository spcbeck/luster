require "./luster"
require "./luster/cli"

exit Luster::CLI.run(ARGV)
