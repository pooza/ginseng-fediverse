module Ginseng
  module Fediverse
    class NoteParser < Parser
      include Package

      ATMARK = '__ATMARK__'.freeze
      HASH = '__HASH__'.freeze

      def default_service
        return MisskeyService.new rescue MeisskeyService.new
      end

      # 🔴 **読めない候補は飛ばす (#346)。** `URI.scan`（pooza/ginseng-core#779）と同じ扱い。
      # 本文の URL らしき文字列は利用側が選べない入力なので、1 つ読めないだけで全体を例外にしない。
      # ⚠ `()` で切るのは MFM のリンク記法のため。`URI.scan` へ寄せると拾う範囲が変わるので寄せていない。
      # ⚠ yield は rescue の外に置く。利用側のブロックが上げた `InvalidURIError` まで飲まない。
      def uris(&block)
        return enum_for(__method__) unless block
        text.scan(%r{https?://[^()[:space:]]+}) do |link|
          uri = Ginseng::URI.parse(link.gsub(/[[:cntrl:]]/, ''))
        rescue Addressable::URI::InvalidURIError
          next
        else
          yield uri
        end
      end

      def to_md
        md = text.dup
        tags.sort_by(&:length).reverse_each do |tag|
          md.gsub!("##{tag}", "[\\#{HASH}#{tag}](#{service.create_uri("/tags/#{tag}")})")
        end
        accts = self.accts.map(&:to_s).sort_by do |acct|
          v = acct.to_s
          (v.scan(/@/).count * 100_000_000) + v.length
        end
        accts.reverse_each do |acct|
          md.sub!(acct, "[#{acct.gsub('@', ATMARK)}](#{service.create_uri("/#{acct}")})")
        end
        md.gsub!(HASH, '#')
        md.gsub!(ATMARK, '@')
        return Parser.sanitize(md)
      end

      def mfmize
        temp = text.dup
        matches = text.scan(/\[.*?\]\(.*?\)/)
        matches.each_with_index do |match, i|
          temp.gsub!(match, "____#{i}____")
        end
        uris.select {|v| v.to_s.start_with?('http')}.each do |uri|
          temp.gsub!(uri.to_s, "[#{uri.host}](#{uri})")
        end
        matches.each_with_index do |match, i|
          temp.gsub!("____#{i}____", match)
        end
        return temp
      end

      def default_max_length
        return @config['/misskey/status/default_max_length']
      end

      def self.visibility_name(name)
        return visibility_names[name.to_sym] if visibility_names.key?(name.to_sym)
        return name.to_s if visibility_names.values.member?(name.to_s)
        return visibility_names[:public]
      rescue
        return visibility_names[:public]
      end

      def self.visibility_names
        names = [:public, :unlisted, :private, :direct].to_h do |name|
          [name.to_sym, Config.instance["/parser/note/visibility/#{name}/name"]]
        end
        return names.merge(names.to_h {|_, v| [v.to_sym, v.to_s]})
      end

      def self.visibility_icon(name)
        return visibility_icons[name.to_sym] if visibility_icons.key?(name.to_sym)
        return name.to_s if visibility_icons.values.member?(name.to_s)
        return nil
      rescue
        return nil
      end

      def self.visibility_icons
        config = Config.instance
        names = [:public, :unlisted, :private, :direct].to_h do |name|
          [name.to_sym, config["/parser/note/visibility/#{name}/icon"].to_s]
        end
        return names.merge([:public, :unlisted, :private, :direct].to_h do |name|
          [
            config["/parser/note/visibility/#{name}/name"].to_sym,
            config["/parser/note/visibility/#{name}/icon"].to_s,
          ]
        end)
      end
    end
  end
end
