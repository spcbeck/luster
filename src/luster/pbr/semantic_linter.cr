module Luster
  module PBR
    # Semantic PBR content linter for normal-map orientation/normalization,
    # ORM/PBR channel degeneracy, and wasted opaque alpha channels.
    module SemanticLinter
      OPAQUE_ALPHA_SLOTS = {
        Slot::Albedo,
        Slot::NormalGL,
        Slot::NormalDX,
        Slot::ORM,
        Slot::AO,
        Slot::Roughness,
        Slot::Glossiness,
        Slot::Metallic,
        Slot::Emissive,
      }

      private struct ChannelStats
        getter mean : Float64
        getter std : Float64
        getter max : Float64

        def initialize(@mean : Float64, @std : Float64, @max : Float64)
        end
      end

      def self.audit(
        path : String,
        info : ImageInfo,
        slot : Slot,
        check_normal_maps : Bool = false,
        check_pbr_channels : Bool = false,
        min_channel_std : Float64 = 0.005,
        forbid_unused_alpha : Bool = false,
      ) : Array(AuditIssue)
        issues = [] of AuditIssue

        if check_normal_maps && slot.normal_dx?
          issues << AuditIssue.new(
            path: path,
            rule: "pbr.normal_directx_y",
            severity: Severity::Error,
            message: "Normal map filename indicates DirectX Y- convention (Godot 4 / glTF 2.0 expects OpenGL Y+)"
          )
        end

        # Skip pixel decoding for compressed GPU containers (cannot decode pixels in pure Crystal).
        return issues if info.format.gpu_container? && !info.lossless?

        need_normal = check_normal_maps && slot.normal?
        need_channels = check_pbr_channels && channel_check_applicable?(slot)
        need_alpha = forbid_unused_alpha && OPAQUE_ALPHA_SLOTS.includes?(slot) && info.has_alpha? && !info.format.gpu_container?

        return issues unless need_normal || need_channels || need_alpha

        cs = slot.srgb? ? ColorSpace::SRGB : ColorSpace::Linear
        img = begin
          Luster.read(path, color_space: cs)
        rescue ex : FormatError
          return issues if info.format.gpu_container?
          raise ex
        end

        if need_normal
          audit_normal_map(path, img, slot, issues)
        end

        if need_channels
          audit_pbr_channels(path, img, slot, min_channel_std, issues)
        end

        if need_alpha && !img.has_transparency?
          issues << AuditIssue.new(
            path: path,
            rule: "pbr.unused_alpha",
            severity: Severity::Error,
            message: "Opaque #{slot.label} texture carries a wasted fully-opaque alpha channel"
          )
        end

        issues
      end

      private def self.channel_check_applicable?(slot : Slot) : Bool
        case slot
        when Slot::ORM, Slot::AO, Slot::Roughness, Slot::Glossiness, Slot::Metallic, Slot::Albedo, Slot::Data
          true
        else
          false
        end
      end

      private def self.audit_normal_map(path : String, img : Image, slot : Slot, issues : Array(AuditIssue)) : Nil
        w = img.width
        h = img.height
        total = w * h
        pix = img.pixels

        opaque_count = 0
        total.times do |i|
          opaque_count += 1 if pix[i * 4 + 3] >= 0.01_f32
        end
        filter_opaque = opaque_count > 0
        sample_count = filter_opaque ? opaque_count : total

        non_unit = 0
        neg_z = 0
        p_buf = Slice(Float64).new(total, 0.0)
        q_buf = Slice(Float64).new(total, 0.0)
        valid_curl = Slice(Bool).new(total, false)

        total.times do |i|
          off = i * 4
          next if filter_opaque && pix[off + 3] < 0.01_f32

          nx = pix[off].to_f64 * 2.0 - 1.0
          ny = pix[off + 1].to_f64 * 2.0 - 1.0
          nz = pix[off + 2].to_f64 * 2.0 - 1.0
          len = Math.sqrt(nx * nx + ny * ny + nz * nz)

          non_unit += 1 if (len - 1.0).abs > 0.15
          neg_z += 1 if nz < -0.02

          if nz > 0.3
            p_buf[i] = -nx / nz
            q_buf[i] = ny / nz
            valid_curl[i] = true
          end
        end

        non_unit_ratio = non_unit.to_f64 / sample_count.to_f64
        neg_z_ratio = neg_z.to_f64 / sample_count.to_f64
        if non_unit_ratio > 0.05 || neg_z_ratio > 0.05
          issues << AuditIssue.new(
            path: path,
            rule: "pbr.normal_non_unit",
            severity: Severity::Error,
            message: "Normal map contains invalid/non-unit vectors (#{(non_unit_ratio * 100.0).round(1)}% non-unit, #{(neg_z_ratio * 100.0).round(1)}% negative-Z)"
          )
        end

        if !slot.normal_dx? && w >= 3 && h >= 3
          dot = 0.0
          pp = 0.0
          qq = 0.0
          curl_samples = 0

          (1...(h - 1)).each do |y|
            row = y * w
            (1...(w - 1)).each do |x|
              idx = row + x
              next unless valid_curl[idx] && valid_curl[idx - 1] && valid_curl[idx + 1] && valid_curl[idx - w] && valid_curl[idx + w]

              py = (p_buf[idx + w] - p_buf[idx - w]) * 0.5
              qx = (q_buf[idx + 1] - q_buf[idx - 1]) * 0.5
              next if py.abs > 0.5 || qx.abs > 0.5

              dot += py * qx
              pp += py * py
              qq += qx * qx
              curl_samples += 1
            end
          end

          if curl_samples >= 16
            denom = Math.sqrt(pp * qq)
            if denom > 1e-4
              score = dot / denom
              if score < -0.5
                issues << AuditIssue.new(
                  path: path,
                  rule: "pbr.normal_directx_y",
                  severity: Severity::Error,
                  message: "Normal map appears inverted (DirectX Y- orientation detected; curl score #{score.round(3)})"
                )
              elsif score < -0.25
                issues << AuditIssue.new(
                  path: path,
                  rule: "pbr.normal_directx_y",
                  severity: Severity::Warning,
                  message: "Normal map may have inverted Y channel (curl score #{score.round(3)})"
                )
              end
            end
          end
        end
      end

      private def self.audit_pbr_channels(
        path : String,
        img : Image,
        slot : Slot,
        min_channel_std : Float64,
        issues : Array(AuditIssue),
      ) : Nil
        r_stats, g_stats, b_stats = compute_channel_stats(img, srgb_perceptual: slot == Slot::Albedo)

        case slot
        when Slot::ORM
          zero_ao = r_stats.max < 0.01
          zero_rough = g_stats.max < 0.01
          if zero_ao
            issues << AuditIssue.new(
              path: path,
              rule: "pbr.orm_zero_ao",
              severity: Severity::Error,
              message: "ORM ambient occlusion channel (R) is all-zero"
            )
          end
          if zero_rough
            issues << AuditIssue.new(
              path: path,
              rule: "pbr.orm_zero_roughness",
              severity: Severity::Error,
              message: "ORM roughness channel (G) is all-zero"
            )
          end

          if r_stats.std < min_channel_std && g_stats.std < min_channel_std && b_stats.std < min_channel_std
            issues << AuditIssue.new(
              path: path,
              rule: "pbr.flat_channel",
              severity: Severity::Error,
              message: "ORM texture is flat across all channels (R/G/B stddev < #{min_channel_std}); likely a degenerate bake"
            )
          else
            if !zero_ao && r_stats.std < min_channel_std
              issues << AuditIssue.new(
                path: path,
                rule: "pbr.flat_channel",
                severity: Severity::Warning,
                message: "ORM AO channel (R) is nearly constant (stddev #{r_stats.std.round(4)} < #{min_channel_std})"
              )
            end
            if !zero_rough && g_stats.std < min_channel_std
              issues << AuditIssue.new(
                path: path,
                rule: "pbr.flat_channel",
                severity: Severity::Warning,
                message: "ORM roughness channel (G) is nearly constant (stddev #{g_stats.std.round(4)} < #{min_channel_std})"
              )
            end
          end
        when Slot::AO
          if r_stats.max < 0.01
            issues << AuditIssue.new(
              path: path,
              rule: "pbr.zero_ao",
              severity: Severity::Error,
              message: "Ambient occlusion map is all-zero"
            )
          elsif r_stats.std < min_channel_std
            issues << AuditIssue.new(
              path: path,
              rule: "pbr.flat_channel",
              severity: Severity::Warning,
              message: "Ambient occlusion map is nearly constant (stddev #{r_stats.std.round(4)} < #{min_channel_std})"
            )
          end
        when Slot::Roughness
          if r_stats.max < 0.01
            issues << AuditIssue.new(
              path: path,
              rule: "pbr.zero_roughness",
              severity: Severity::Error,
              message: "Roughness map is all-zero"
            )
          elsif r_stats.std < min_channel_std
            issues << AuditIssue.new(
              path: path,
              rule: "pbr.flat_channel",
              severity: Severity::Warning,
              message: "Roughness map is nearly constant (stddev #{r_stats.std.round(4)} < #{min_channel_std})"
            )
          end
        when Slot::Glossiness
          if r_stats.std < min_channel_std
            issues << AuditIssue.new(
              path: path,
              rule: "pbr.flat_channel",
              severity: Severity::Warning,
              message: "Glossiness map is nearly constant (stddev #{r_stats.std.round(4)} < #{min_channel_std})"
            )
          end
        when Slot::Metallic
          if r_stats.std < min_channel_std && r_stats.mean > 0.01 && r_stats.mean < 0.99
            issues << AuditIssue.new(
              path: path,
              rule: "pbr.flat_channel",
              severity: Severity::Warning,
              message: "Metallic map is nearly constant mid-range (mean #{r_stats.mean.round(3)}, stddev #{r_stats.std.round(4)} < #{min_channel_std})"
            )
          end
        when Slot::Albedo
          max_rgb = Math.max(r_stats.max, Math.max(g_stats.max, b_stats.max))
          luma_mean = 0.2126 * r_stats.mean + 0.7152 * g_stats.mean + 0.0722 * b_stats.mean
          if max_rgb < 0.02 && luma_mean < 0.005
            issues << AuditIssue.new(
              path: path,
              rule: "pbr.blank_basecolor",
              severity: Severity::Error,
              message: "Basecolor/albedo map is blank/all-black"
            )
          elsif r_stats.std < min_channel_std && g_stats.std < min_channel_std && b_stats.std < min_channel_std
            issues << AuditIssue.new(
              path: path,
              rule: "pbr.flat_channel",
              severity: Severity::Warning,
              message: "Basecolor/albedo map is nearly constant (R/G/B stddev < #{min_channel_std})"
            )
          end
        when Slot::Data
          max_rgb = Math.max(r_stats.max, Math.max(g_stats.max, b_stats.max))
          if max_rgb < 0.01
            issues << AuditIssue.new(
              path: path,
              rule: "pbr.blank_data",
              severity: Severity::Error,
              message: "Data map is blank/all-zero"
            )
          end
        end
      end

      private def self.compute_channel_stats(img : Image, srgb_perceptual : Bool = false) : {ChannelStats, ChannelStats, ChannelStats}
        pix = img.pixels
        total = img.width * img.height

        opaque_count = 0
        total.times do |i|
          opaque_count += 1 if pix[i * 4 + 3] >= 0.01_f32
        end
        filter_opaque = opaque_count > 0
        n = (filter_opaque ? opaque_count : total).to_f64

        sum_r = 0.0
        sum_g = 0.0
        sum_b = 0.0
        sum2_r = 0.0
        sum2_g = 0.0
        sum2_b = 0.0
        max_r = 0.0
        max_g = 0.0
        max_b = 0.0

        total.times do |i|
          off = i * 4
          next if filter_opaque && pix[off + 3] < 0.01_f32

          r = (srgb_perceptual ? ColorSpace.linear_to_srgb(pix[off]) : pix[off]).to_f64
          g = (srgb_perceptual ? ColorSpace.linear_to_srgb(pix[off + 1]) : pix[off + 1]).to_f64
          b = (srgb_perceptual ? ColorSpace.linear_to_srgb(pix[off + 2]) : pix[off + 2]).to_f64

          sum_r += r
          sum_g += g
          sum_b += b
          sum2_r += r * r
          sum2_g += g * g
          sum2_b += b * b
          max_r = r if r > max_r
          max_g = g if g > max_g
          max_b = b if b > max_b
        end

        mean_r = sum_r / n
        mean_g = sum_g / n
        mean_b = sum_b / n

        var_r = Math.max(0.0, (sum2_r / n) - mean_r * mean_r)
        var_g = Math.max(0.0, (sum2_g / n) - mean_g * mean_g)
        var_b = Math.max(0.0, (sum2_b / n) - mean_b * mean_b)

        {
          ChannelStats.new(mean_r, Math.sqrt(var_r), max_r),
          ChannelStats.new(mean_g, Math.sqrt(var_g), max_g),
          ChannelStats.new(mean_b, Math.sqrt(var_b), max_b),
        }
      end
    end
  end
end
