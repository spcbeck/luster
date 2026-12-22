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
        sections = Hash(String, Hash(String, String)).new { |hash, key| hash[key] = {} of String => String }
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
      def self.audit(image_path : String, info : ImageInfo) : Array(AuditIssue)
        issues = [] of AuditIssue
        import_path = "#{image_path}.import"
        return issues unless File.file?(import_path)

        content = begin
          File.read(import_path)
        rescue ex : File::Error
          raise Error.new("Cannot read '#{import_path}': #{ex.message}")
        end

        parsed = parse(content)
        _, slot = PBR::Detector.classify(image_path)
        max_dim = Math.max(info.width, info.height)

        if slot.normal?
          if parsed.param("process/normal_map_invert_y") == "true"
            issues << AuditIssue.new(
              path: import_path,
              rule: "godot4.normal_invert_y",
              severity: Severity::Error,
              message: "Normal map has process/normal_map_invert_y=true in .import (Godot 4 expects OpenGL Y+ normals)"
            )
          end

          if parsed.param("compress/normal_map") == "0"
            issues << AuditIssue.new(
              path: import_path,
              rule: "godot4.normal_map_disabled",
              severity: Severity::Error,
              message: "Normal map has compress/normal_map=0 in .import (enable normal map compression)"
            )
          end
        end

        skip_hdr_or_cube = info.format.hdr? || info.face_count == 6

        if info.format.hdr?
          if parsed.param("process/hdr_as_srgb") == "true"
            issues << AuditIssue.new(
              path: import_path,
              rule: "godot4.hdr_as_srgb",
              severity: Severity::Error,
              message: "HDR texture has process/hdr_as_srgb=true in .import (destroys linear HDR radiance)"
            )
          end

          if parsed.param("compress/mode") == "1"
            issues << AuditIssue.new(
              path: import_path,
              rule: "godot4.hdr_lossy_compression",
              severity: Severity::Error,
              message: "HDR texture uses compress/mode=1 (Lossy WebP clamps HDR dynamic range to [0, 1])"
            )
          end

          if parsed.param("compress/normal_map") == "1"
            issues << AuditIssue.new(
              path: import_path,
              rule: "godot4.hdr_normal_map_enabled",
              severity: Severity::Error,
              message: "HDR texture has compress/normal_map=1 in .import"
            )
          end

          if parsed.param("compress/mode") == "2" && parsed.param("compress/hdr_compression") == "0"
            issues << AuditIssue.new(
              path: import_path,
              rule: "godot4.hdr_compression_disabled",
              severity: Severity::Warning,
              message: "HDR texture uses VRAM Compressed mode with compress/hdr_compression=0 (disabled)"
            )
          end

          if parsed.param("process/hdr_clamp_exposure") == "true"
            issues << AuditIssue.new(
              path: import_path,
              rule: "godot4.hdr_clamp_exposure",
              severity: Severity::Warning,
              message: "HDR texture has process/hdr_clamp_exposure=true in .import (clips bright HDR highlights)"
            )
          end
        end

        already_block_compressed = info.format.gpu_container? && !info.lossless?
        if max_dim >= 512 && !skip_hdr_or_cube && !already_block_compressed && info.bit_depth < 16
          compress_mode = parsed.param("compress/mode")
          if compress_mode == "0" || compress_mode == "3"
            mode_label = compress_mode == "0" ? "Lossless" : "VRAM Uncompressed"
            issues << AuditIssue.new(
              path: import_path,
              rule: "godot4.uncompressed_vram",
              severity: Severity::Warning,
              message: "Large #{info.width}x#{info.height} texture uses compress/mode=#{compress_mode} (#{mode_label}) instead of VRAM Compressed"
            )
          end
        end

        if max_dim >= 256 && !skip_hdr_or_cube && info.mip_levels <= 1 && parsed.param("mipmaps/generate") == "false"
          issues << AuditIssue.new(
            path: import_path,
            rule: "godot4.missing_mipmaps",
            severity: Severity::Warning,
            message: "#{info.width}x#{info.height} texture has mipmaps/generate=false in .import"
          )
        end

        issues
      end
    end
  end
end
