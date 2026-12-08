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

      def self.parse_vram_budget(str : String) : Int64
        s = str.strip.downcase
        if s.ends_with?("gb")
          val = s[0...-2].strip.to_f64? || raise ValidationError.new("Invalid --max-vram value '#{str}'")
          (val * 1024.0 * 1024.0 * 1024.0).round.to_i64
        elsif s.ends_with?("mb")
          val = s[0...-2].strip.to_f64? || raise ValidationError.new("Invalid --max-vram value '#{str}'")
          (val * 1024.0 * 1024.0).round.to_i64
        elsif s.ends_with?("kb")
          val = s[0...-2].strip.to_f64? || raise ValidationError.new("Invalid --max-vram value '#{str}'")
          (val * 1024.0).round.to_i64
        elsif s.ends_with?("b")
          val = s[0...-1].strip.to_f64? || raise ValidationError.new("Invalid --max-vram value '#{str}'")
          val.round.to_i64
        else
          val = s.to_f64? || raise ValidationError.new("Invalid --max-vram value '#{str}'")
          (val * 1024.0 * 1024.0).round.to_i64
        end
      end
    end
  end
end
