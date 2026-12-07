module Luster
  module Godot
    # Audits existing Godot 4 `*.import` sidecar files alongside textures for
    # common misconfigurations (DirectX invert-Y on OpenGL normals, uncompressed VRAM,
    # missing mipmaps). Never modifies or overwrites `.import` files.
    module ImportAuditor
      struct ParsedImport
        getter sections : Hash(String, Hash(String, String))

        def initialize(@sections : Hash(String, Hash(String, String)))
        end

        def param(key : String) : String?
          @sections["params"]?.try(&.[key]?)
        end
      end

      def self.parse(content : String) : ParsedImport
        sections = Hash(String, Hash(String, String)).new { |h, k| h[k] = {} of String => String }
        current = ""

        content.each_line do |raw_line|
          line = raw_line.strip
          next if line.empty? || line.starts_with?(';') || line.starts_with?('#')

          if line.starts_with?('[') && line.ends_with?(']')
            current = line[1...-1].strip
            next
          end

          if eq_idx = line.index('=')
            key = line[0...eq_idx].strip
            val = line[(eq_idx + 1)..].strip
            sections[current][key] = val
          end
        end

        ParsedImport.new(sections)
      end

      # Audits the `.import` file adjacent to `image_path` (if it exists) and returns issues.
      def self.audit(image_path : String, info : ImageInfo) : Array(Checker::Issue)
        issues = [] of Checker::Issue
        import_path = "#{image_path}.import"
        return issues unless File.file?(import_path)

        parsed = parse(File.read(import_path))
        _, slot = PBR::Detector.classify(image_path)
        max_dim = Math.max(info.width, info.height)

        if slot.normal?
          if parsed.param("process/normal_map_invert_y") == "true"
            issues << Checker::Issue.new(
              path: import_path,
              rule: "godot4.normal_invert_y",
              severity: "error",
              message: "Normal map has process/normal_map_invert_y=true in .import (Godot 4 expects OpenGL Y+ normals)"
            )
          end

          if parsed.param("compress/normal_map") == "0"
            issues << Checker::Issue.new(
              path: import_path,
              rule: "godot4.normal_map_disabled",
              severity: "error",
              message: "Normal map has compress/normal_map=0 in .import (enable normal map compression)"
            )
          end
        end

        if max_dim >= 512
          compress_mode = parsed.param("compress/mode")
          if compress_mode == "0" || compress_mode == "3"
            mode_label = compress_mode == "0" ? "Lossless" : "VRAM Uncompressed"
            issues << Checker::Issue.new(
              path: import_path,
              rule: "godot4.uncompressed_vram",
              severity: "warning",
              message: "Large #{info.width}x#{info.height} texture uses compress/mode=#{compress_mode} (#{mode_label}) instead of VRAM Compressed"
            )
          end
        end

        if max_dim >= 256 && parsed.param("mipmaps/generate") == "false"
          issues << Checker::Issue.new(
            path: import_path,
            rule: "godot4.missing_mipmaps",
            severity: "warning",
            message: "#{info.width}x#{info.height} texture has mipmaps/generate=false in .import"
          )
        end

        issues
      end
    end
  end
end
