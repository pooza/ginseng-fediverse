require 'tmpdir'

module Ginseng
  module Fediverse
    class Service
      include Package

      # 無毒化で、URL の手前にあると **mfm-js が scheme を食う**トークンの開き (#298)。
      # ⚠ `:name` は絵文字コード（`:https:`）、`$[name.arg=v,` は fn。🔴 fn は閉じなくても
      # `$[https` まで**テキストとして**読み進めるので、残りの `@` がメンションになる。
      # ⚠ 名前の文字は mfm-js の写し（`/[a-z0-9_+-]/i`・u フラグなし）。Ruby の `/i` は
      # `ſ` `K` を英字として扱うので、**ASCII を並べて `/i` を使わない**。
      SCHEME_EATING_HEAD = /(?::[a-zA-Z0-9_+-]*|\$\[[a-zA-Z0-9_.,=-]*)\z/

      # mfm-js のハッシュタグ名が止まる空白（`space` と `newLine`）。🔴 Ruby の `[[:space:]]`
      # は NBSP・U+2028 なども含むが、**mfm-js のタグ名はそれを越えて scheme まで食う**。
      MFM_SPACE = /[ \u3000\t\r\n]/

      attr_reader :token, :http
      attr_accessor :mulukhiya_enable

      def initialize(uri = nil, token = nil)
        @config = config_class.instance
        @token = token || default_token
        @mulukhiya_enable = false
        @http = http_class.new
        # 🔴🔴 **ガードは継承ではなく prepend で差し込む (#280 / #282)。**
        # ⚠⚠ 利用側は全員 `http_class` を自前の HTTP へ差し替えているので、
        # `Ginseng::HTTP` のサブクラスとして足すと**継承経路に現れない** — この
        # gem が出す要求だけに、**`http_class` が何を返しても**効かせる。
        # ⚠ 挿すのは `ginseng-core` の `guard_redirects!` (#289)。2.0.0 より古い core には
        # 無いので、床を gemspec に持つ。
        @http.guard_redirects!
        @http.base_uri = uri ? URI.parse(uri) : default_uri
      end

      def uri
        return http.base_uri
      end

      def token=(token)
        @token = token
        @account = nil
      end

      def mulukhiya_enable?
        return @mulukhiya_enable || false
      end

      alias mulukhiya? mulukhiya_enable?

      def retry_limit
        return http.retry_limit
      end

      def retry_limit=(cnt)
        http.retry_limit = cnt
      end

      def nodeinfo
        headers = {'X-Mulukhiya' => Package.full_name}
        r = http.get('/.well-known/nodeinfo', {headers:}).parsed_response
        return http.get(r['links'].first['href'], {headers:}).parsed_response
      rescue
        return {}
      end

      alias info nodeinfo

      def node_name
        return nodeinfo.dig('metadata', 'nodeName')
      end

      def maintainer_name
        return nodeinfo.dig('metadata', 'maintainer', 'name')
      end

      def maintainer_email
        return nodeinfo.dig('metadata', 'maintainer', 'email')
      end

      def max_post_text_length
        return nil
      end

      def max_media_attachments
        return nil
      end

      def characters_reserved_per_url
        return nil
      end

      def upload(path, params = {})
        raise ImplementError, "'#{__method__}' not implemented"
      end

      # 🔴 **この口だけは、リダイレクトを追うと明示する (#311)。** `http` にはガード
      # （`guard_redirects!`）を挿してあり、⚠⚠ ガードは**クエリの名前**（`token` / `key` /
      # `sig` / `X-Amz-Signature` など）で「資格情報を運ぶ要求」と読むと 3xx を追わない。
      # あれは宛先が 1 つに決まっている API の口のためのもので、ここは**第三者の URL**
      # （フィードの添付・webhook の `image_url`）を取りに行く — 署名付きの画像 URL が
      # 3xx を返すだけで添付が `GatewayError` になっていた。
      # ⚠ **この GET は投稿先の資格情報を運ばない**（ヘッダを渡していない）。クエリの値は
      # その URL 自身のもので、リダイレクト先へは再送されない。
      # 🔴🔴 **取りにいく先のホストを検証する (#312)。** 初段も、リダイレクトの各ホップも
      # `remote_resource_host_validator` を通る。⚠ 無かった間は、渡された URL を無検証で
      # 取りにいき、取れたものを投稿先へ上げていた（内部の応答が読める SSRF）。
      # ⚠ **呼び出しごとに差し替えるなら `params[:host_validator]`。**
      # 🔴🔴 **`nil` は「既定のまま」で、検証を外すのは `false`（リリース前レビュー）。**
      # ⚠⚠ `{host_validator: 設定や探索の結果}` が不具合で `nil` になったときに、守りが
      # 黙って外れないようにする。⚠ `upload` へは渡さない — あちらの `params` は
      # 投稿先へ出す要求のためのもの。⚠ 渡された hash は書き換えない (#258)。
      def upload_remote_resource(uri, params = {})
        params = params.dup
        validator = params.delete(:host_validator)
        validator = remote_resource_host_validator if validator.nil?
        dir = Dir.mktmpdir(nil, File.join(environment_class.dir, 'tmp/media'))
        path = File.join(dir, uri.to_s.sha256)
        # ⚠ **`.body` を書く。** `max_bytes:` を付けると応答の `to_s` は本文を返さない
        # （`Net::ReadAdapter` の inspect になる。ginseng-core 7.1.0 で実測）。
        File.write(path, http.get(uri, remote_resource_options(uri, validator)).body.to_s)
        return upload(path, params)
      ensure
        FileUtils.rm_rf(dir) if dir
      end

      # リモートの添付として受け取るバイト数の上限 (#317)。⚠ **利用側の上書き点。**
      #
      # ⚠ 第三者の URL から来る応答をそのまま `tmp/media` へ書くので、上限が無いと巨大な応答で
      # ディスクとメモリを食う。超えると `Ginseng::TooLargeError`（`GatewayError` の子）。
      # ⚠ 既定は 256 MiB。投稿先の既定の上限（Mastodon の動画は 99 MB、Misskey の `maxFileSize` は
      # 250 MB）より上に置いて、投稿先が受けるものをここで落とさない。nil を返すと上限を掛けない
      # （9.0.0 までと同じ）。⚠⚠ 上限を超えると新しく例外が上がるので 10.0.0（major）にした。
      # ⚠ 本文は丸ごとメモリに持つので、並行で呼ぶ利用側はその本数ぶん持ちうる。
      # ⚠ core 2.4.1 より前は、`TooLargeError` のメッセージに URL が載る（ginseng-core#689）。
      def remote_resource_max_bytes
        return 256 * 1024 * 1024
      end

      # リモートの添付を取りにいく先のホストを検証する callable (#312)。⚠ **利用側の上書き点。**
      #
      # ⚠ 既定は `Ginseng::PublicHost.validator`（`TootURI` / `NoteURI` の #306 と同じ）。
      # ⚠⚠ **何が落ちるか・何が変わるかは `NoteURI#host_validator` の説明が正本**
      # （IP アドレスのリテラル、短い名前、内部に解決される名前、解決できない名前・
      # 一時的な解決の失敗＝再送なし・ログなし、`/etc/hosts` は見ない、🔴 プロキシ越しは
      # `PinningError`）。どれも `GatewayError`（の子）になる。
      # ⚠⚠ **接続は、検証したアドレスへ固定される**（DNS リバインディングを塞ぐため）。
      # 🔴 アドレスを回している CDN では、選んだ 1 本が落ちていると取れない。固定を外したい
      # 利用側は、**真偽値を返す** validator に差し替える（文字列を返すとそこへ固定される）。
      # 🔴 **固定を外すと、リバインディングは戻る**（検証のあとで、名前が内部へ解決されうる）。
      # ⚠ **このメソッドが** nil / false を返すと検証しない（6.0.0 より前と同じ）。
      # 🔴 **外す条件を URL の中身から作らないこと**（同じく `NoteURI#host_validator`）。
      def remote_resource_host_validator
        return Ginseng::PublicHost.validator
      end

      def fetch_featured_tags(id, params = {})
        return nil
      end

      def fetch_followed_tags(params = {})
        return nil
      end

      def filters(params = {})
        return nil
      end

      def announcements(params = {})
        return nil
      end

      def create_uri(href)
        return http.create_uri(href)
      end

      def create_streaming_uri(stream = 'user')
        raise ImplementError, "'#{__method__}' not implemented"
      end

      alias streaming_uri create_streaming_uri

      # ストリーミングに接続するときに付けるヘッダ (#334)。
      #
      # 🔴 **トークンは URL ではなくここで渡す。** クエリに載せると、逆プロキシ（nginx など）の
      # アクセスログにそのまま残る。⚠ `streaming_uri` にはトークンを入れないので、接続する側は
      # このヘッダを必ず付けること。
      # 🔴🔴 **付け忘れたときの見え方はサーバーで違う。** Mastodon は 401 で接続できない。
      # ⚠⚠ Misskey は**黙って匿名で接続し、認証の要るチャンネル（`main` / `homeTimeline`）だけが
      # 来なくなる**（エラーは出ない）。⚠ Misskey がヘッダを受けるのは 13.14.0 から。
      # ⚠ Pleroma と Meisskey はヘッダを受けないので、ここは `{}`（Pleroma は `streaming_protocols`、
      # Meisskey はクエリで渡す）。
      def create_streaming_headers
        raise ImplementError, "'#{__method__}' not implemented"
      end

      alias streaming_headers create_streaming_headers

      # ストリーミングに接続するときの WebSocket のサブプロトコル（`Sec-WebSocket-Protocol`）。
      #
      # ⚠ **トークンをここで渡すのは Pleroma 系だけ。**Pleroma 系のストリーミングは `Authorization` を
      # 読まないが、`Sec-WebSocket-Protocol` は読むので、URL に載せずに済む。ほかは `[]`。
      # 接続する側は `Faye::WebSocket::Client.new(uri, streaming_protocols, headers: streaming_headers)`
      # の形で渡す。
      def create_streaming_protocols
        return []
      end

      alias streaming_protocols create_streaming_protocols

      # ⚠⚠ **渡された hash を書き換えないこと (#258)。** 複製せずに書き込むと、
      # 呼び側の hash に `X-Mulukhiya` や（`MastodonService` では）**設定の
      # トークン**が残り、**同じ hash を使い回す次の要求（別ホスト宛でも）へ
      # 持ち越される**。⚠ 呼び出しは 3 サービス 38 箇所あり、そのすべてが
      # `create_headers(params[:headers])` の形なので、**複製はここに 1 つ置く**。
      # ⚠ `ginseng-core` も同じ型を `HTTP#request` 側の複製で潰している。
      def create_headers(headers = {})
        headers = (headers || {}).dup
        headers['X-Mulukhiya'] ||= package_class.full_name unless mulukhiya_enable?
        return headers
      end

      def default_token
        raise ImplementError, "'#{__method__}' not implemented"
      end

      def default_uri
        raise ImplementError, "'#{__method__}' not implemented"
      end

      # 🔴🔴 **入口で ASCII-8BIT のラベルだけ剥がす (#276)。**
      #
      # ⚠⚠ **`Text.relabel` を使う（`relabel_binary` を直に呼ばない）。** 🔴 あちらには
      # BINARY かどうかの検査が無いので、**他の符号化のラベルを踏み潰す**。
      # ⚠ **`to_s` で受けない** — `nil` が `""` に化けて、🔴 **本文が無いのに空の投稿**が出る。
      #
      # ⚠⚠ **「本番の口は無事」は成り立っていなかった。** `#276` は `escape_sigils` を
      # 直接呼ぶ経路だけが落ちると書いていたが、**こちらは例外にならずに黙って化ける**。
      # 🔴 実測（`v3.0.0`）: `"ほげ #tag @pooza".b` → `"������ # tag @ pooza"`。
      # ⚠ `sanitize!` が中で Nokogiri に渡すので、**ASCII-8BIT のラベルが付いた
      # 妥当な UTF-8 が、1 文字ずつ置換文字に潰される**。
      # ⚠⚠ **Sequel / SQLite は非 ASCII をこの形で返す**ので、利用側は素直に踏む
      # （`pooza/makoto2#171` / `#280`）。
      #
      # 🔴🔴 **ここでは `to_utf8` を使わない（弾かない）。** ⚠⚠ **本番の投稿の口**なので、
      # 妥当でないバイト列で例外を上げると **その枠が 1 通も投稿されなくなる** —
      # `#277` が困っていることそのものを、こちらが作ることになる。
      # ⚠ **ラベルを剥がすだけなら中身は 1 バイトも動かない**ので、
      # 🔴 **いま通っているものは全部そのまま通る**（追加だけの変更）。
      # ⚠ 妥当でないバイト列は従来どおり `sanitize!` の先で潰れる（挙動を変えない）。
      def self.sanitize_status(text)
        text = Text.relabel(text).dup
        text.delete!("\n") if text.match?(/<br.*?>/)
        text.gsub!(/[[:blank:]]*<br.*?>/, "\n")
        text.gsub!(%r{[[:blank:]]*</p.*?>}, "\n\n")
        text.gsub!(/<p.*?>/, '')
        text.sanitize!
        return escape_sigils(text).strip
      end

      # 🔴 **本文を投稿先に再解釈させないための区切りを入れる**（#273）。
      #
      # ⚠⚠ **当てるのは「実際にリンク化する `#` / `@`」だけ。** 以前は
      # `gsub!(/[@#]/, '\\0 ')` で無条件に全部置換していたが、⚠ **無毒化の必要が
      # 無い場所まで目に見えて壊していた** — 実データ（`pooza/makoto2` の楽曲
      # コーパス 4,305 行）では `@` を含む曲名 12 行がすべて `H@ppy Together!!!`
      # 系で、**投稿先のメンションに 1 件も当たらないのに `H@ ppy` に変わっていた**。
      #
      # ⚠⚠ **判定はこの gem の正本（`Parser` のパターン ＝ config/lib.yaml）を使う。**
      # 🔴 **投稿先 1 実装の正規表現を写さない** — 写すと向こうが動いた日に黙ってずれる。
      # ⚠ `MastodonService.escape_sigils` は投稿先を決めた口なので写している（#321）。上流が動いたら追う。
      #
      # ⚠ **区切りは半角スペースのまま。ZWSP へは寄せない**（#273 で判断）。
      # 効き目は同等だが、🔴 **ZWSP は「壊れているのに壊れて見えない」状態を作り**、
      # コピペ・検索・他実装へ見えない文字が付いて回る。⚠ **スペースなら、次に読む
      # 人が「なぜここに空白が」と辿れる。**
      #
      # ⚠⚠ **当てるのは `Parser.hashtag_sigil_pattern`**（#275）。タグ名は抽出が
      # 拾うものすべてに当たり（`hashtag/sigil_name`・#350）、🔴 **境界を広く取る** —
      # 無毒化は「広く」、抽出は「正確」で向きが逆なため。
      # ⚠ **数字だけのタグ**（`#123`）を拾わないのは正しい — 🔴 Mastodon は `[[:alpha:]]` を
      # 1 文字要求し、mfm-js は ASCII の数字のみを弾くので、**どちらもタグにしない**。
      # ⚠ 全角などの数字だけの名前（`#１２３`）は Misskey がタグにするが、下の限界に含める。
      # 🔴🔴 **「拾えないのはそれだけ」ではない（リリース前レビュー）。** ⚠⚠ mfm-js の
      # 名前の文字集合は Mastodon よりはるかに広く（除くのは空白と記号の一部だけ）、
      # **`#-tag` `#☆` `#😀` は Misskey がタグにするのに、ここでは素通りする**。
      # ⚠ 当たるタグ名を Mastodon に揃えている以上こうなる（広げると本文を壊す）ので、
      # **限界として引き受けている**。
      #
      # ⚠⚠ **置換は元の印をそのまま残す（半角 `#` を決め打ちにしない）** —
      # 🔴 全角 `＃` を半角へ寄せると、**無毒化のついでに本文を書き換える**ことになる。
      def self.escape_sigils(text)
        # ⚠⚠ **当てるパターンが UTF-8 なので、先に寄せる (#276)。** 🔴 `hashtag_pattern`
        # は `·`（U+00B7）を含むため、**ASCII-8BIT の文字列に当てると
        # `Encoding::CompatibilityError`** になる。⚠ `v2.0.0` でこれを公開したので、
        # **直接呼ぶ経路が新しく狭かった**。
        # ⚠ `sanitize_status` 経由では既に寄っているので、そちらでは何も起きない。
        text = Text.to_utf8(text, "#{name}.#{__callee__}")
        # 🔴 **URL の範囲には当てない**（`sigil/url_pattern`）。境界を広げたぶん、
        # URL の途中の `_@name` `_#frag` まで区切って壊すため。
        # 🔴🔴 **ただし、手前のトークンが scheme を食う URL は除外しない (#298)。**
        # mfm-js はそれを URL と読まないので、**中の `@` がメンションになる**
        # （`詳細:https://x/@a` は `:https:` が絵文字になり `@a` に通知が飛ぶ・実測 0.26.0）。
        # ⚠ **パターンは 1 回だけ組む。**`hashtag_sigil_pattern` は 1 回数 ms かかり、URL ごとに
        # 組むと 10KB の本文で 2.4 秒かかっていた（#298 のリリース前の実測）。
        # ⚠ **位置はバイトで持つ。**和文字を含む本文の文字位置は先頭から数え直すので、
        # 文字位置で切り出すと 1 回が O(n) になり、本文の長さの二乗で遅くなっていた。
        patterns = [Parser.hashtag_sigil_pattern, Parser.acct_sigil_pattern]
        escaped = +''
        # flushed: 無毒化して escaped へ移し終えた位置 / prev_end: 直前の URL の終わり
        flushed = prev_end = 0
        tainted = false
        text.to_enum(:scan, Parser.sigil_url_pattern).each do
          matched = Regexp.last_match
          start, finish = matched.byteoffset(0)
          gap = text.byteslice(prev_end...start)
          prev_end = finish
          tainted = sigil_in_run(gap, tainted)
          # 🔴 `~~` を含む URL も除外しない — ネストが上限（Misskey は 20）に達すると
          # mfm-js は 1 文字ずつ読み、URL の途中の `~~` で打ち消し線を閉じる。
          if tainted || gap.match?(SCHEME_EATING_HEAD) || matched[0].include?('~~')
            # 🔴 除外しなかった URL は、**同じ連なりの後ろの URL も汚す** — 中の `@` `#` や、
            # 末尾の `$` と次の `[` で開く fn（`:https://x/$[https://y/@a`）が scheme を食う。
            tainted = true
            next
          end
          escaped << escape_sigils_outside_url(text.byteslice(flushed...start), patterns)
          escaped << matched[0]
          flushed = finish
        end
        return escaped << escape_sigils_outside_url(text.byteslice(flushed..), patterns)
      end

      # 空白（`MFM_SPACE`）を挟まずに `#` / `@` が先行しているかを、直前の URL までの
      # 結果 `tainted` に `gap` を足して返す。⚠⚠ **ハッシュタグとメンションの名前が
      # どこまで伸びるかは写さず、空白までの連なり全体を見る**（安全側）。
      # mfm-js のタグ名は `#タグ・https` のように scheme まで食う（実測 0.26.0）。
      # ⚠ 連なりを毎回切り出さず、直前の URL からの差分だけを見る（長い本文で二次にしない）。
      def self.sigil_in_run(gap, tainted)
        index = gap.rindex(MFM_SPACE)
        return gap[(index + 1)..].match?(/[#@]/) if index
        return tainted || gap.match?(/[#@]/)
      end
      private_class_method :sigil_in_run

      def self.escape_sigils_outside_url(text, patterns = nil)
        hashtag, acct = patterns || [Parser.hashtag_sigil_pattern, Parser.acct_sigil_pattern]
        text = text.gsub(hashtag) do
          matched = Regexp.last_match
          "#{matched[0].delete_suffix(matched[1])} #{matched[1]}"
        end
        # 🔴 **ホスト部の `@` も、直前が ASCII 英数でなければ区切る (#298)。** `@admin_@adminp`
        # は mfm-js でも 1 つのメンション（ホスト `adminp`）だが、**先頭だけ区切ると
        # `_@adminp` が新しいメンションになる**。⚠ `@aſ@b` も同じ（`ſ` は `/i` で名前に入る）。
        return text.gsub(acct) do
          Regexp.last_match(1).gsub(/(?<![a-zA-Z0-9])@/, '@ ')
        end
      end

      def self.create_tag(word)
        return "##{create_tag_base(word)}"
      end

      def self.create_tag_base(word)
        return word.strip.gsub(/[^[:alnum:]]+/, '_').gsub(/(^[_#]+|_$)/, '')
      end

      private

      # 🔴🔴 **userinfo（`user:pass@`）を持つ URL では明示しない（リリース前レビュー）。**
      # ⚠⚠ 明示はガードの判定を**丸ごと**素通しするので、クエリの名前だけでなく
      # userinfo の判定も外れる。HTTParty は userinfo を Basic に移し、🔴 **ホスト名しか
      # 比べない**ので、同じホストの別ポートや `https` → `http` へ Basic が再送される
      # （実測。pooza/ginseng-core#653 が塞いだのと同じ形）。⚠ いまは検証を外した
      # （`false`）ときだけの話 — 検証つきの経路は `ginseng-core` が追い、オリジンが
      # 変わると資格情報を落とす。それでも明示しないほうへ倒しておく。
      # ⚠ 明示しなければガードが決める — userinfo 付きの URL の 3xx は、これまでどおり
      # `GatewayError` になる。⚠ 読めない URL も明示しない（ガードは安全側へ倒す）。
      # 🔴 **どの枝でも `host_validator` と `max_bytes` は落とさない (#312 / #317)。** 読めない URL の
      # 枝で作り直すと、そこだけ検証や上限が外れる。⚠ なので `rescue` は URL を読むところだけに置く。
      def remote_resource_options(uri, validator)
        options = validator ? {host_validator: validator} : {}
        max_bytes = remote_resource_max_bytes
        options[:max_bytes] = max_bytes if max_bytes
        return options unless remote_resource_followable?(uri)
        return options.merge(follow_redirects: true)
      end

      # ⚠ userinfo を持つ URL と、読めない URL は追うと明示しない（上の説明）。
      def remote_resource_followable?(uri)
        return Ginseng::URI.parse(uri.to_s).userinfo.blank?
      rescue StandardError
        return false
      end

      def oauth_client_path
        return File.join(environment_class.dir, 'tmp/cache/oauth_cilent.json')
      end

      def clear_oauth_client
        FileUtils.rm_f(oauth_client_path)
      end
    end
  end
end
