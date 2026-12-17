module Luster
  module CLI
    module Formatters
      def self.format_bytes(bytes : Int64) : String
        if bytes >= 1024_i64 * 1024_i64
          "#{(bytes.to_f64 / (1024.0 * 1024.0)).round(2)} MB"
        elsif bytes >= 1024_i64
          "#{(bytes.to_f64 / 1024.0).round(1)} KB"
        else
          "#{bytes} B"
        end
      end

      def self.print_table(io : IO, headers : Array(String), rows : Array(Array(String))) : Nil
        widths = headers.map(&.size)
        rows.each do |row|
          row.each_with_index do |cell, idx|
            widths[idx] = Math.max(widths[idx], cell.size)
          end
        end

        header_line = headers.map_with_index { |header, idx| header.ljust(widths[idx]) }.join("  ")
        sep_line = widths.map { |w| "-" * w }.join("  ")
        io.puts header_line
        io.puts sep_line

        rows.each do |row|
          line = row.map_with_index { |cell, idx| cell.ljust(widths[idx]) }.join("  ")
          io.puts line
        end
      end

      def self.resolve_output_format(output_path : String, explicit : Format?) : Format
        explicit || Format.from_extension?(output_path) || Format::PNG
      end

      def self.resolve_out_dir_and_stem(out_target : String, default_stem : String) : {String, String}
        if File.extname(out_target).empty?
          {out_target, default_stem}
        else
          {File.dirname(out_target), File.basename(out_target, File.extname(out_target))}
        end
      end

      def self.warn_ignored_container_flags(
        stderr : IO,
        format : Format,
        pixel_format : GPUPixelFormat?,
        supercompression : Codec::KTX2::Supercompression,
        gen_mips : Bool = false,
        ktx2_mode : Ktx2Mode? = nil,
      ) : Nil
        if !format.gpu_container?
          if gen_mips
            stderr.puts "Warning: --mips is ignored for non-container format '#{format.label}' (use .ktx2 or .dds)"
          end
          if pixel_format || !supercompression.none?
            stderr.puts "Warning: --pixel-format/--supercompression are ignored for non-container format '#{format.label}'"
          end
          if ktx2_mode
            stderr.puts "Warning: --ktx2-mode '#{ktx2_mode.label}' is ignored for non-ktx2 format '#{format.label}'"
          end
        elsif format.dds?
          if !supercompression.none?
            stderr.puts "Warning: --supercompression '#{supercompression.label}' is ignored for dds format (only supported for ktx2)"
          end
          if ktx2_mode
            stderr.puts "Warning: --ktx2-mode '#{ktx2_mode.label}' is ignored for dds format (only supported for ktx2)"
          end
        end
      end

      def self.parse_vram_budget(str : String) : Int64
        Checker.parse_vram_budget(str)
      end

      class DecodeLimitArgs
        property max_pixels : Int64? = nil
        property max_decoded_mb : Int32? = nil

        def register(opt_parser : OptionParser) : Nil
          opt_parser.on("--max-pixels N", "Maximum decoded image pixel count (default #{DecodeLimits::DEFAULT_MAX_PIXELS})") do |v|
            @max_pixels = v.to_i64? || raise ValidationError.new("Invalid --max-pixels value '#{v}'")
          end
          opt_parser.on("--max-decoded-mb MB", "Maximum decoded image memory budget in MiB (default #{DecodeLimits::DEFAULT_MAX_DECODED_MB})") do |v|
            @max_decoded_mb = v.to_i32? || raise ValidationError.new("Invalid --max-decoded-mb value '#{v}'")
          end
        end

        def with_limits(fallback_max_pixels : Int64? = nil, fallback_max_decoded_mb : Int32? = nil, &)
          eff_px = @max_pixels || fallback_max_pixels
          eff_mb = @max_decoded_mb || fallback_max_decoded_mb
          if eff_px || eff_mb
            limits = DecodeLimits.from_mb(max_pixels: eff_px, max_decoded_mb: eff_mb)
            Codec.with_decode_limits(limits) do
              yield
            end
          else
            yield
          end
        end
      end
    end
  end
end
