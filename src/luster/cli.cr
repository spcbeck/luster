require "./cli/formatters"
require "./cli/commands/inspect"
require "./cli/commands/check"
require "./cli/commands/pack"
require "./cli/commands/unpack"
require "./cli/commands/transform"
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
        unpack    Split packed ORM or multi-channel textures back into separate grayscale maps
        transform Deterministic 2D crop, flip, orthogonal rotate, and pad (with --normal vector fixup)
        normal    Flip Y, renormalize, convert height->normal, or RNM detail blend
        resize    Linear-space resizing (single-file or parallel batch/--in-place with per-slot caps)
        bleed     Dilate RGB into transparent pixels to prevent dark fringe halos
        cook      Batch-compile PBR sets & HDR skyboxes (partial sets, height->normal, local overrides, luster.yml)
        mips      Generate linear-space mipmap chains, mip strips, or KTX2/DDS containers (with BasisU --ktx2-mode)
        sky       Convert equirectangular <-> cubemap/cross/strip, adjust HDR exposure/tonemap (alias: cube)

      Options:
        --max-pixels N       Maximum decoded image pixel count (default #{DecodeLimits::DEFAULT_MAX_PIXELS})
        --max-decoded-mb MB  Maximum decoded image memory budget in MiB (default #{DecodeLimits::DEFAULT_MAX_DECODED_MB})
        -v, --version        Show version
        -h, --help           Show help

      Run 'luster <command> --help' for command-specific flags.
      TEXT

    def self.run(args : Array(String), stdout : IO = STDOUT, stderr : IO = STDERR) : Int32
      remaining, global_px, global_mb = extract_leading_decode_limits(args)
      if remaining.empty?
        stdout.puts BANNER
        return 0
      end

      cmd = remaining[0]
      rest = remaining[1..]

      execute_with_limits = -> do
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
        when "unpack"
          Commands::Unpack.run(rest, stdout, stderr)
        when "transform"
          Commands::Transform.run(rest, stdout, stderr)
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
      end

      if global_px || global_mb
        Codec.with_decode_limits(DecodeLimits.from_mb(max_pixels: global_px, max_decoded_mb: global_mb)) do
          execute_with_limits.call
        end
      else
        execute_with_limits.call
      end
    rescue ex : OptionParser::Exception | Luster::Error | ArgumentError | File::Error
      stderr.puts "Error: #{ex.message}"
      1
    end

    private def self.extract_leading_decode_limits(args : Array(String)) : {Array(String), Int64?, Int32?}
      max_px : Int64? = nil
      max_mb : Int32? = nil
      idx = 0

      while idx < args.size
        arg = args[idx]
        if arg == "--max-pixels"
          val = args[idx + 1]? || raise ValidationError.new("Missing value for --max-pixels")
          max_px = val.to_i64? || raise ValidationError.new("Invalid --max-pixels value '#{val}'")
          idx += 2
        elsif arg.starts_with?("--max-pixels=")
          val = arg["--max-pixels=".size..]
          max_px = val.to_i64? || raise ValidationError.new("Invalid --max-pixels value '#{val}'")
          idx += 1
        elsif arg == "--max-decoded-mb"
          val = args[idx + 1]? || raise ValidationError.new("Missing value for --max-decoded-mb")
          max_mb = val.to_i32? || raise ValidationError.new("Invalid --max-decoded-mb value '#{val}'")
          idx += 2
        elsif arg.starts_with?("--max-decoded-mb=")
          val = arg["--max-decoded-mb=".size..]
          max_mb = val.to_i32? || raise ValidationError.new("Invalid --max-decoded-mb value '#{val}'")
          idx += 1
        else
          break
        end
      end

      {args[idx..], max_px, max_mb}
    end
  end
end
