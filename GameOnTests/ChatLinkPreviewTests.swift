import Foundation
import Testing
@testable import DuelFantasy

struct ChatLinkPreviewTests {
    @Test func firstWebLinkBecomesCardWithoutLosingCaptionOrOtherLinks() throws {
        let link = try #require(ChatPreviewLink(body: "🏀 Read this https://x.com/Reporter/status/2114839265448521986?s=46\nAlso https://espn.com/nba"))
        #expect(link.caption == "🏀 Read this \nAlso https://espn.com/nba")
        #expect(link.isXPost)
        #expect(link.url.query == "s=46")
        #expect(link.fetchURL.query == nil)
        #expect(ChatPreviewLink(body: "https://espn.com/nba")?.caption == "")
        #expect(ChatPreviewLink(body: "no links here") == nil)
    }

    @Test func xAliasesShareCacheButLookalikeDomainsDoNot() throws {
        let x = try #require(ChatPreviewLink(body: "https://x.com/a/status/2114839265448521986?s=46"))
        let twitter = try #require(ChatPreviewLink(body: "https://mobile.twitter.com/a/status/2114839265448521986"))
        #expect(x.cacheKey == twitter.cacheKey)
        #expect(twitter.fetchURL.host == "x.com")
        #expect(!ChatPreviewLink(body: "https://x.com.evil.org/a/status/2114839265448521986")!.isXPost)
        #expect(!ChatPreviewLink(body: "https://x.com/a")!.isXPost)
    }

    @Test func automaticFetchRejectsLocalAndCredentialURLs() {
        for raw in ["file:///etc/hosts", "http://127.0.0.1/x", "http://192.168.1.1", "http://[::1]/", "http://device.local/x",
                    "https://example.com:8443/x", "https://user:secret@example.com/x", "http://localhost/x", "https://a.internal/x"] {
            #expect(!ChatPreviewLink.isPublicWebURL(URL(string: raw)!))
        }
        #expect(ChatPreviewLink.isPublicWebURL(URL(string: "https://www.espn.com/nba/story/_/id/123")!))
    }

    @Test func openGraphHandlesAttributeOrderQuotesAndRelativeImages() {
        let html = """
        <HTML><HEAD><title>Fallback</title>
        <META content='A &gt; B &amp; a &#x1F3C0;' property='og:title'>
        <meta name="description" content="Fallback description">
        <meta property="og:description" content="First &quot;real&quot; story&#39;s details">
        <meta content="/cover.jpg?a=1&amp;b=2" property="og:image">
        <meta name='author' content='A Reporter'></HEAD>
        <meta property='og:title' content='Body must not replace title'></HTML>
        """
        let metadata = ChatLinkMetadata.parse(html: html, baseURL: URL(string: "https://news.example.com/story")!)
        #expect(metadata.title == "A > B & a 🏀")
        #expect(metadata.summary == "First \"real\" story's details")
        #expect(metadata.author == "A Reporter")
        #expect(metadata.imageURL?.absoluteString == "https://news.example.com/cover.jpg?a=1&b=2")
    }

    @Test func ignoresScriptsCommentsAndUnsafePreviewImages() {
        let html = """
        <head><script>var x = "<meta property='og:title' content='Script'>"</script>
        <!--<meta property='og:title' content='Comment'>-->
        <title>Actual title</title><meta property='og:image' content='http://127.0.0.1/picture'></head>
        """
        let metadata = ChatLinkMetadata.parse(html: html, baseURL: URL(string: "https://example.com")!)
        #expect(metadata.title == "Actual title")
        #expect(metadata.imageURL == nil)
    }

    @Test func xEmbedDecodesPostTextWithoutExecutingMarkup() throws {
        let data = try JSONSerialization.data(withJSONObject: ["author_name": "Reporter", "html": "<blockquote><p lang='en'>Trade news &amp; notes<br>It&#39;s official 🏀</p>— author <script>alert(1)</script></blockquote>"])
        let preview = try #require(ChatLinkMetadata.xEmbed(data))
        #expect(preview.title == "Reporter")
        #expect(preview.summary == "Trade news & notes\nIt's official 🏀")
        #expect(ChatLinkMetadata.xEmbed(Data("{}".utf8)) == nil)
    }
}
