module Ginseng
  module Fediverse
    class ServiceTest < TestCase
      def test_create_tag
        assert_equal('#宮本佳那子', Service.create_tag('宮本佳那子'))
        assert_equal('#宮本_佳那子', Service.create_tag('宮本 佳那子'))
        assert_equal('#宮本_佳那子', Service.create_tag('宮本 佳那子 '))
        assert_equal('#宮本_佳那子', Service.create_tag('#宮本 佳那子 '))
      end

      def test_create_tag_base
        assert_equal('宮本佳那子', Service.create_tag_base('宮本佳那子'))
        assert_equal('宮本_佳那子', Service.create_tag_base('宮本 佳那子'))
        assert_equal('宮本_佳那子', Service.create_tag_base('宮本 佳那子 '))
        assert_equal('宮本_佳那子', Service.create_tag_base('#宮本 佳那子 '))
      end

      # 🔴🔴 **BINARY のラベルが付いた本文が、黙って化けていた (#276)。**
      #
      # ⚠⚠ **`#276` は「本番の口は無事」と書いていたが、成り立っていなかった** —
      # 例外にならず、`sanitize!` の中の Nokogiri で**1 文字ずつ置換文字に潰れる**。
      # 🔴 実測（`v3.0.0`）: `"ほげ #tag @pooza".b` → `"������ # tag @ pooza"`。
      # ⚠ **Sequel / SQLite が非 ASCII をこの形で返す**ので、利用側は素直に踏む。
      def test_sanitize_status_keeps_a_binary_labelled_body
        assert_equal('ほげ # tag @ pooza', Service.sanitize_status('ほげ #tag @pooza'.b))
      end

      # ⚠⚠ **本番の投稿の口なので、妥当でないバイト列でも例外にしない。**
      # 🔴 ここで上げると**その枠が 1 通も投稿されなくなる** — `#277` が困っている
      # ことそのものを、こちらが作ることになる。⚠ `v3.0.0` と同じ結果であること。
      def test_sanitize_status_does_not_start_rejecting_what_it_used_to_pass
        assert_equal("abc\uFFFD # tag", Service.sanitize_status("abc\xFF #tag".b))
        assert_equal('ほげ # tag', Service.sanitize_status('ほげ #tag'.encode('Windows-31J')))
      end

      # 🔴🔴 **入口を緩めないこと（リリース前レビュー）。** ⚠⚠ `to_s` で受けると
      # `nil` が `""` に化けて、**本文が無いのに空の投稿が出る**。`v3.0.0` と同じく
      # 落ちること。
      def test_sanitize_status_still_refuses_what_is_not_a_string
        [nil, 123, :sym].each do |value|
          assert_raise(NoMethodError) {Service.sanitize_status(value)}
        end
      end

      # 🔴🔴 **BINARY 以外のラベルを踏み潰さないこと（リリース前レビュー）。**
      # ⚠⚠ `Text.relabel_binary` には BINARY かどうかの検査が無いので、素の文字列に
      # 直に当てると **`force_encoding` で他の符号化のラベルが消える** — バイト列が
      # たまたま妥当な UTF-8 になるものが化ける。
      def test_sanitize_status_does_not_stamp_utf8_on_another_encoding
        # ⚠ ISO-8859-1 の "Ã©" は**バイト列としては妥当な UTF-8**（U+00E9）なので、
        # 検査が抜けると「é」に化ける。
        text = "\xC3\xA9".dup.force_encoding(Encoding::ISO_8859_1)

        assert_equal(Encoding::ISO_8859_1, text.encoding, '前提')
        assert_true(text.dup.force_encoding(Encoding::UTF_8).valid_encoding?, '前提')
        assert_equal('Ã©', Service.sanitize_status(text))
      end

      # 🔴 **`escape_sigils` を直接呼ぶ経路だけが落ちていた (#276)。**
      # ⚠ `hashtag_sigil_pattern` は `·`（U+00B7）を含む UTF-8 の正規表現なので、
      # ASCII-8BIT の文字列に当てると `Encoding::CompatibilityError` になっていた。
      def test_escape_sigils_takes_a_binary_labelled_string
        assert_equal('ほげ # tag', Service.escape_sigils('ほげ #tag'.b))
      end

      # ⚠⚠ **こちらは公開した API の口なので、寄せられないものは弾く (#248 と同じ方針)。**
      # 🔴 どの入口かも残す (#263)。
      def test_escape_sigils_rejects_what_it_cannot_convert
        error = assert_raise(ValidateError) {Service.escape_sigils("abc\xFF".b)}
        assert_include(error.message, 'Service.escape_sigils')
      end

      def test_sanitize_status
        assert_equal('宮本佳那子', Service.sanitize_status('<p>宮本佳那子</p>'))
        assert_equal("宮本佳那子\n宮本佳那子", Service.sanitize_status('宮本佳那子<br>宮本佳那子'))
        assert_equal("宮本佳那子\n宮本佳那子", Service.sanitize_status('宮本佳那子<br/>宮本佳那子<br>'))
        assert_equal("宮本佳那子\n宮本佳那子", Service.sanitize_status('宮本佳那子<br />宮本佳那子 '))
      end

      # Mastodon がリンク化しない位置は書き換えない (#321)。
      def test_mastodon_escape_sigils_keeps_what_mastodon_does_not_link
        [
          '曲名#featuring', 'ラブ@pooza', '_@admin', 'x=@alice', 'info@example.com',
          'https://mastodon.social/@alice', 'https://example.com/#frag', '#123'
        ].each do |text|
          assert_equal(text, MastodonService.escape_sigils(text))
        end
      end

      # 🔴 URL の形でも `Account::MENTION_RE` に当たれば通知が飛ぶ (#321)。
      def test_mastodon_escape_sigils_breaks_what_mastodon_links
        {
          '曲名 https://foo/-@alice' => '曲名 https://foo/-@ alice',
          'https://192.168.0.1/.@alice' => 'https://192.168.0.1/.@ alice',
          'https://example.music/.@alice' => 'https://example.music/.@ alice',
          '@alice' => '@ alice',
          '「@alice」' => '「@ alice」',
          'a @alice@example.com' => 'a @ alice@example.com',
          '#tag' => '# tag',
          '曲 #tag' => '曲 # tag',
          '＃タグ' => '＃ タグ',
          # 🔴 境界に `/i` を効かせると、`ß` の畳み込みで素通りする。
          'Weiß @alice' => 'Weiß @ alice',
          'ﬁ @alice' => 'ﬁ @ alice',
          'ﬃ-@alice' => 'ﬃ-@ alice',
        }.each do |src, expected|
          assert_equal(expected, MastodonService.escape_sigils(src))
        end
      end

      def test_mastodon_escape_sigils_takes_a_binary_labelled_string
        assert_equal('ほげ # tag', MastodonService.escape_sigils('ほげ #tag'.b))
      end

      def test_sanitize_status_follows_the_service
        assert_equal('曲名#featuring', MastodonService.sanitize_status('<p>曲名#featuring</p>'))
        assert_equal('曲名# featuring', Service.sanitize_status('<p>曲名#featuring</p>'))
        assert_equal('曲名# featuring', MisskeyService.sanitize_status('<p>曲名#featuring</p>'))
      end

      # ⚠ Pleroma の境界は測っていないので広いほうのまま。
      def test_pleroma_escape_sigils_stays_on_the_wide_boundary
        assert_equal('曲名# featuring', PleromaService.escape_sigils('曲名#featuring'))
      end

      # ⚠ **HTML の除去と区切りの挿入が同じ口で起きる**（#273）。
      def test_sanitize_status_escapes_sigils
        assert_equal('# キボウレインボウ#', Service.sanitize_status('<p>#キボウレインボウ#</p>'))
        assert_equal('IDOLM@STER', Service.sanitize_status('<p>IDOLM@STER</p>'))
        assert_equal("♪ # キボウレインボウ#\n@ pooza", Service.sanitize_status('♪ #キボウレインボウ#<br>@pooza'))
      end

      def test_escape_sigils
        assert_equal('# キボウレインボウ#', Service.escape_sigils('#キボウレインボウ#'))
        assert_equal('IDOLM@STER', Service.escape_sigils('IDOLM@STER'))
        assert_equal('# a # b', Service.escape_sigils('#a #b'))
        assert_equal('## tag', Service.escape_sigils('##tag'))
        assert_equal('', Service.escape_sigils(''))
      end

      # 🔴🔴 **細工した本文で時間がかからないこと (#350)。**`sanitize_status` は遠隔のフィード本文に
      # 当たるので、遅いと DoS になり、`hashtag/timeout`（1 秒）に当たると投稿できない。
      # ⚠ 前の形は、どれかの本文で 5 秒を超えるか `Regexp::TimeoutError` になる（いまは各 0.2 秒以下）。
      def test_escape_sigils_is_fast_on_crafted_runs
        [
          [' #a', '·' * 200].join * 1500,
          [' #1', '·' * 300].join * 1000,
          [' #1', "\u0301" * 300].join * 1000,
          [' #1', '・' * 300].join * 1000,
          [' #', '1' * 300].join * 2000,
          " #1#{'·' * 300_000}",
          " #1#{"\u0301" * 300_000}",
        ].each do |text|
          [Service, MastodonService].each do |service|
            started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
            service.escape_sigils(text)

            assert_operator(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5, "#{service.name} #{text[0, 5]}")
          end
        end
      end

      # 🔴 **抽出がタグと読む名前は、無毒化でも必ず区切る (#350)。**名前のパターンを分けたので、
      # 無毒化の側だけ狭まると素通りし、広がると本文を壊す。5 字までの組み合わせを全部見る。
      # ⚠ 中黒は意図して抽出と違えてある（#354）ので、ここの文字には入れない。
      def test_escape_sigils_agrees_with_the_parser_on_names
        chars = ['1', 'a', '_', '·', "\u200c", "\u0301", '-']
        pattern = Parser.hashtag_pattern
        names = (1..5).flat_map {|n| chars.repeated_permutation(n).map(&:join)}
        text = names.map {|name| "##{name}"}.join("\n")
        expected = names.map {|name| pattern.match?("##{name}") ? "# #{name}" : "##{name}"}.join("\n")

        assert_equal(expected, Service.escape_sigils(text))
        assert_equal(expected, MastodonService.escape_sigils(text))
      end

      # 🔴 **中黒 `・` を区切りにした名前も区切る (#354)。**抽出では外しているが（#275）、
      # Mastodon も Misskey もタグにする。
      def test_escape_sigils_covers_names_with_a_middle_dot
        {
          '#2・5次元' => '# 2・5次元',
          '#1・2' => '# 1・2',
          '#1・・2' => '# 1・・2',
          "#1・\u200c·2" => "# 1・\u200c·2",
          '#_・1' => '# _・1',
          '＃2・5次元' => '＃ 2・5次元',
          '#プリキュア・オールスターズ' => '# プリキュア・オールスターズ',
        }.each do |src, expected|
          assert_equal(expected, Service.escape_sigils(src))
          assert_equal(expected, MastodonService.escape_sigils(src))
        end
      end

      # ⚠ ZWNJ で終わる名前がタグかどうかは、ZWNJ が `[[:word:]]` に入る版かどうかで決まる。
      def test_escape_sigils_middle_dots_before_a_trailing_zwnj
        name = "1・・\u200c"
        expected = "\u200c".match?(/[[:word:]]/) ? "# #{name}" : "##{name}"

        assert_equal(expected, Service.escape_sigils("##{name}"))
        assert_equal(expected, MastodonService.escape_sigils("##{name}"))
      end

      # ⚠ 中黒で始まる名前と、中黒の後ろに語字が無い名前を、Mastodon はタグにしない。
      # Misskey はタグにするが、`#-tag` などと同じく限界として引き受けている（`Service.escape_sigils`）。
      def test_escape_sigils_keeps_a_trailing_middle_dot
        ['#1・', '#・1', '#・'].each do |text|
          assert_equal(text, Service.escape_sigils(text))
          assert_equal(text, MastodonService.escape_sigils(text))
        end
      end

      # ⚠ 無毒化は名前の長さに上限を持たない。`name` の上限（30 字 × 2）は抽出の都合。
      def test_escape_sigils_covers_a_name_after_a_long_run
        text = "#1#{'·' * 100}2"

        assert_equal(text.sub('#', '# '), Service.escape_sigils(text))
        assert_equal(text.sub('#', '# '), MastodonService.escape_sigils(text))
      end

      # 🔴🔴 **`@` の境界が抽出用のままで、Misskey がメンションにする形を素通りしていた。**
      # ⚠⚠ mfm-js は**直前が ASCII 英数のときだけ**メンションにしない（実測 0.26.0）ので、
      # 和文字・`_`・`/`（`曲/@admin`・#295）の直後の `@` も通知が飛ぶ。⚠ 曲名・アーティスト名は第三者が付ける。
      def test_escape_sigils_acct_on_misskey_boundary
        assert_equal('ラブ@ pooza', Service.escape_sigils('ラブ@pooza'))
        assert_equal('_@ admin', Service.escape_sigils('_@admin'))
        assert_equal('曲「@ admin」', Service.escape_sigils('曲「@admin」'))
        assert_equal('ラブ@ pooza@misskey.io', Service.escape_sigils('ラブ@pooza@misskey.io'))
        assert_equal('x.@ pooza', Service.escape_sigils('x.@pooza'))
        assert_equal('曲/@ admin', Service.escape_sigils('曲/@admin'))
        assert_equal('a/@ admin', Service.escape_sigils('a/@admin'))
      end

      # ⚠ **広げすぎない。**どこもメンションにしない形は壊さない（#273 の `H@ppy` と同じ失敗）。
      def test_escape_sigils_acct_keeps_what_nobody_links
        assert_equal('H@ppy Together!!!', Service.escape_sigils('H@ppy Together!!!'))
        assert_equal('info@example.com', Service.escape_sigils('info@example.com'))
        assert_equal('ラブ＠pooza', Service.escape_sigils('ラブ＠pooza'))
        assert_equal('https://mstdn.example.com/@pooza', Service.escape_sigils('https://mstdn.example.com/@pooza'))
      end

      # 🔴 **ハッシュタグも `/` の直後を区切る (#297)。**mfm-js は `曲/#タグ` もタグにする（実測 0.28.0）。
      def test_escape_sigils_hashtag_after_slash
        assert_equal('曲/# タグ', Service.escape_sigils('曲/#タグ'))
        assert_equal('a/# tag', Service.escape_sigils('a/#tag'))
        assert_equal('example.com/# anchor', Service.escape_sigils('example.com/#anchor'))
        assert_equal('HTTPS://x/# anchor', Service.escape_sigils('HTTPS://x/#anchor'))
        assert_equal('a#b', Service.escape_sigils('a#b'))
        assert_equal('EPA#タグ', Service.escape_sigils('EPA#タグ'))
        assert_equal('EP1#タグ', Service.escape_sigils('EP1#タグ'))
        assert_equal('https://example.com/#anchor', Service.escape_sigils('https://example.com/#anchor'))
      end

      # 対になる `()` は mfm-js も URL に含めるので、その先を区切らない (#297)。
      def test_escape_sigils_keeps_urls_with_paired_parentheses
        [
          'https://a.com/(x)/@admin', 'https://a.com/()/@admin',
          'https://en.wikipedia.org/wiki/Foo_(song)#History', 'https://a.com/(@admin)'
        ].each do |text|
          assert_equal(text, Service.escape_sigils(text))
        end
      end

      # 🔴 **`[]` は対でも URL に含めない (#297)。**`]` がリンクのラベルや fn を閉じると、
      # その先の `@` `#` がメンション・タグになる（実測 0.28.0）。
      def test_escape_sigils_breaks_after_square_brackets
        assert_equal('[https://a.com/[x](https://b.com)@ admin', Service.escape_sigils('[https://a.com/[x](https://b.com)@admin'))
        assert_equal('[曲 https://a.com/[x](https://b.com)# tag', Service.escape_sigils('[曲 https://a.com/[x](https://b.com)#tag'))
        # ネストの上限（Misskey は 20）では、URL の途中の `]` で fn が閉じる
        nested = "#{'$[x ' * 20}https://a.com/[x]"

        assert_equal("#{nested}@ admin", Service.escape_sigils("#{nested}@admin"))
      end

      # 🔴 対にならない括弧の先は URL ではなく、`@` がメンションになる (#297)。
      # ⚠ 入れ子は mfm-js の上限しだいで URL から外れるので、区切る側に倒す。
      def test_escape_sigils_breaks_after_unpaired_brackets
        assert_equal('https://a.com)@ admin', Service.escape_sigils('https://a.com)@admin'))
        assert_equal('https://a.com/(x/@ admin', Service.escape_sigils('https://a.com/(x/@admin'))
        assert_equal('(https://a.com/x)@ admin', Service.escape_sigils('(https://a.com/x)@admin'))
        assert_equal('https://a.com/(x]/@ admin', Service.escape_sigils('https://a.com/(x]/@admin'))
        assert_equal('https://a.com/((x))/@ admin', Service.escape_sigils('https://a.com/((x))/@admin'))
        assert_equal('https://a.com/(曲)/@ admin', Service.escape_sigils('https://a.com/(曲)/@admin'))
      end

      # 🔴 **URL の途中は区切らない（#290 Codex P2）。**境界を広げたぶん、`_@` `_#` が
      # URL の中で当たるようになった。⚠ mfm-js は URL を丸ごと食うので守る相手がいない。
      def test_escape_sigils_keeps_urls
        assert_equal('https://example.com/_@admin', Service.escape_sigils('https://example.com/_@admin'))
        assert_equal('https://example.com/_#frag', Service.escape_sigils('https://example.com/_#frag'))
        assert_equal('ラブ@ pooza https://example.com/_@admin', Service.escape_sigils('ラブ@pooza https://example.com/_@admin'))
        assert_equal('https://example.com/"@ admin', Service.escape_sigils('https://example.com/"@admin'))
        assert_equal('# a https://example.com/_#b # c', Service.escape_sigils('#a https://example.com/_#b #c'))
      end

      # 🔴🔴 **mfm-js が URL と読まない範囲は除外しない (#298)。**除外すると中の `@` が
      # メンションとして残り、**通知が飛ぶ**（すべて実測 0.26.0）。
      def test_escape_sigils_urls_misskey_does_not_read
        # scheme は小文字だけ（mfm-js の `https?://` は大文字小文字を区別する）
        assert_equal('HTTPS://x/@ admin', Service.escape_sigils('HTTPS://x/@admin'))
        # `:https:` が絵文字コードになる。⚠ 「詳細:URL」は普通に書かれる形
        assert_equal('詳細:https://x/@ admin', Service.escape_sigils('詳細:https://x/@admin'))
        assert_equal('a:bhttps://x/@ admin', Service.escape_sigils('a:bhttps://x/@admin'))
        # 手前のメンション・タグが scheme まで食う
        assert_equal('@ https://x/@ admin', Service.escape_sigils('@https://x/@admin'))
        assert_equal('# タグ・https://x/@ admin', Service.escape_sigils('#タグ・https://x/@admin'))
        assert_equal('#0**http://@ admin', Service.escape_sigils('#0**http://@admin'))
        # 閉じない fn も `$[https` までテキストとして読み進める
        assert_equal('$[https://x/@ admin', Service.escape_sigils('$[https://x/@admin'))
        assert_equal('$[x.y=1,https://x/@ admin', Service.escape_sigils('$[x.y=1,https://x/@admin'))
        # 🔴 mfm-js のタグ名は NBSP・U+2028 を越える（止まるのは半角・全角空白、タブ、改行だけ）
        assert_equal("#12\u00A0https://x/@ admin", Service.escape_sigils("#12\u00A0https://x/@admin"))
        assert_equal("#12\u2028https://x/@ admin", Service.escape_sigils("#12\u2028https://x/@admin"))
        # 除外しなかった URL の末尾の `$` と次の `[` で fn が開く
        assert_equal(':https://x/$[https://y/@ admin', Service.escape_sigils(':https://x/$[https://y/@admin'))
        # ネストの上限（Misskey は 20）では URL の途中の `~~` で打ち消し線が閉じる
        assert_equal("#{'>' * 19}~~https://x/~~@ admin", Service.escape_sigils("#{'>' * 19}~~https://x/~~@admin"))
        # ⚠ 除外しなかった URL の中の `#` も、同じ連なりの後ろの URL を食う
        assert_equal('詳細:https://x/#0**あhttps://y/@ b', Service.escape_sigils('詳細:https://x/#0**あhttps://y/@b'))
      end

      # ⚠ 空白で区切られていれば、手前の `#` `@` `:` は URL を食わない。
      def test_escape_sigils_keeps_urls_after_a_space
        assert_equal('詳細: https://x/@admin', Service.escape_sigils('詳細: https://x/@admin'))
        assert_equal('# タグ https://x/@admin', Service.escape_sigils('#タグ https://x/@admin'))
        assert_equal('(https://x/@admin)', Service.escape_sigils('(https://x/@admin)'))
      end

      # 🔴 **Ruby の `/i` は `ſ`（U+017F）を英字として扱う (#298)。**mfm-js（u フラグなし）は
      # 扱わないので、`ſ@admin` はメンションになる。
      def test_escape_sigils_long_s
        assert_equal('ſ@ admin', Service.escape_sigils('ſ@admin'))
        assert_equal('ſ# tag', Service.escape_sigils('ſ#tag'))
        assert_equal("\u212A# tag", Service.escape_sigils("\u212A#tag"))
        assert_equal('https://xſ/@ admin', Service.escape_sigils('https://xſ/@admin'))
      end

      # 🔴 **ホスト部に見える `@` も区切る (#298)。**`@admin_@adminp` を 1 つとして食い、
      # 先頭だけ区切ると `_@adminp` がメンションとして残る。
      def test_escape_sigils_acct_host_part
        assert_equal('@ admin_@ adminp', Service.escape_sigils('@admin_@adminp'))
        assert_equal('@ aſ@ b', Service.escape_sigils('@aſ@b'))
      end
    end
  end
end
