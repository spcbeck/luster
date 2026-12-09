require "./cli/formatters"
require "./cli/commands/inspect"
require "./cli/commands/check"
require "./cli/commands/pack"
require "./cli/commands/normal"
require "./cli/commands/resize"
require "./cli/commands/bleed"
require "./cli/commands/cook"
require "./cli/commands/mips"
require "./cli/commands/sky"

module Luster
  module CLI
    BANNER = <<-TEXT
      luster #{Luster::VERSION} — Pure-Crystal PBR & game texture pipeline CLI

      Usage:
        luster <command> [options]

      Commands:
        inspect   Inspect image metadata and estimated GPU VRAM usage
        check     Lint textures against budgets, Godot 4 .import hygiene, and PBR channel/normal quality
        pack      Channel-pack or swizzle maps (including --orm for Godot 4 / glTF 2.0)
        normal    Flip Y, renormalize, convert height->normal, or RNM detail blend
        resize    Linear-space resizing (single-file or parallel batch/--in-place with per-slot caps)
        bleed     Dilate RGB into transparent pixels to prevent dark fringe halos
        cook      Batch-compile PBR texture sets (folder auto-detect, glob rules, --in-place, or luster.yml)
        mips      Generate linear-space mipmap chains, mip strips, or KTX2/DDS containers (with BasisU --ktx2-mode)
        sky       Convert equirectangular <-> cubemap/cross/strip, adjust HDR exposure/tonemap (alias: cube)

      Options:
        -v, --version   Show version
        -h, --help      Show help

      Run 'luster <command> --help' for command-specific flags.
      TEXT

    def self.run(args : Array(String), stdout : IO = STDOUT, stderr : IO = STDERR) : Int32
      if args.empty?
        stdout.puts BANNER
        return 0
      end

      cmd = args[0]
      rest = args[1..]

      case cmd
      when "-v", "--version", "version"
        stdout.puts "luster #{Luster::VERSION}"
        0
      when "-h", "--help", "help"
        stdout.puts BANNER
        0
      when "inspect"
        Commands::Inspect.run(rest, stdout, stderr)
      when "check"
        Commands::Check.run(rest, stdout, stderr)
      when "pack"
        Commands::Pack.run(rest, stdout, stderr)
      when "normal"
        Commands::Normal.run(rest, stdout, stderr)
      when "resize"
        Commands::Resize.run(rest, stdout, stderr)
      when "bleed"
        Commands::Bleed.run(rest, stdout, stderr)
      when "cook"
        Commands::Cook.run(rest, stdout, stderr)
      when "mips"
        Commands::Mips.run(rest, stdout, stderr)
      when "sky", "cube"
        Commands::Sky.run(rest, stdout, stderr)
      else
        stderr.puts "Error: unknown command '#{cmd}'"
        stderr.puts BANNER
        1
      end
    rescue ex : OptionParser::Exception | Luster::Error | ArgumentError | File::Error
      stderr.puts "Error: #{ex.message}"
      1
    end
  end
end
