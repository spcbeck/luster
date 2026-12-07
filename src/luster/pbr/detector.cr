module Luster
  module PBR
    # Recognized PBR texture slot types.
    enum Slot
      Albedo
      NormalGL
      NormalDX
      AO
      Roughness
      Glossiness
      Metallic
      Emissive
      Height
      ORM
      Unknown

      def normal? : Bool
        self == NormalGL || self == NormalDX
      end

      def srgb? : Bool
        self == Albedo || self == Emissive
      end

      def linear? : Bool
        !srgb? && self != Unknown
      end

      def label : String
        case self
        when Albedo     then "albedo"
        when NormalGL   then "normal_gl"
        when NormalDX   then "normal_dx"
        when AO         then "ao"
        when Roughness  then "roughness"
        when Glossiness then "glossiness"
        when Metallic   then "metallic"
        when Emissive   then "emissive"
        when Height     then "height"
        when ORM        then "orm"
        else                 "unknown"
        end
      end
    end

    # Classifies PBR texture filenames by suffix conventions (AmbientCG, Poly Haven, Substance, Godot).
    module Detector
      # Ordered longest-first so compound suffixes (e.g. `_normal_dx`) match before `_normal`.
      SUFFIX_RULES = [
        {"ambient_occlusion", Slot::AO},
        {"ambientocclusion", Slot::AO},
        {"normal_dx", Slot::NormalDX},
        {"normal_gl", Slot::NormalGL},
        {"displacement", Slot::Height},
        {"roughness", Slot::Roughness},
        {"glossiness", Slot::Glossiness},
        {"metalness", Slot::Metallic},
        {"base_color", Slot::Albedo},
        {"basecolor", Slot::Albedo},
        {"normaldx", Slot::NormalDX},
        {"normalgl", Slot::NormalGL},
        {"emissive", Slot::Emissive},
        {"emission", Slot::Emissive},
        {"metallic", Slot::Metallic},
        {"occlusion", Slot::AO},
        {"diffuse", Slot::Albedo},
        {"nor_dx", Slot::NormalDX},
        {"nor_gl", Slot::NormalGL},
        {"normal", Slot::NormalGL},
        {"height", Slot::Height},
        {"albedo", Slot::Albedo},
        {"rough", Slot::Roughness},
        {"gloss", Slot::Glossiness},
        {"metal", Slot::Metallic},
        {"color", Slot::Albedo},
        {"emit", Slot::Emissive},
        {"bump", Slot::Height},
        {"disp", Slot::Height},
        {"diff", Slot::Albedo},
        {"col", Slot::Albedo},
        {"nrm", Slot::NormalGL},
        {"nor", Slot::NormalGL},
        {"rgh", Slot::Roughness},
        {"met", Slot::Metallic},
        {"orm", Slot::ORM},
        {"ao", Slot::AO},
      ]

      DELIMITERS = {'_', '-', '.', ' '}

      # Classifies a filename into `{material_stem, Slot}`.
      def self.classify(filename : String) : {String, Slot}
        base = File.basename(filename, File.extname(filename))
        lower = base.downcase

        SUFFIX_RULES.each do |suffix, slot|
          next unless lower.ends_with?(suffix)
          prefix_len = base.size - suffix.size
          if prefix_len == 0
            return {base, slot}
          end
          delim = base[prefix_len - 1]
          if DELIMITERS.includes?(delim)
            stem = base[0...(prefix_len - 1)].rstrip("_-. ")
            stem = base[0...prefix_len] if stem.empty?
            return {stem, slot}
          end
        end

        {base, Slot::Unknown}
      end

      # Discovers PBR material sets in `dir` grouped by material stem.
      def self.discover_sets(dir : String) : Array(Set)
        raise Error.new("Directory '#{dir}' does not exist") unless Dir.exists?(dir)

        groups = Hash(String, Hash(Slot, String)).new { |h, k| h[k] = {} of Slot => String }

        Dir.children(dir).sort.each do |entry|
          path = File.join(dir, entry)
          next unless File.file?(path)
          next unless Format.from_extension?(path)

          stem, slot = classify(entry)
          next if slot.unknown?
          groups[stem][slot] ||= path
        end

        groups.keys.sort.map do |stem|
          Set.new(name: stem, slots: groups[stem])
        end
      end
    end
  end
end
