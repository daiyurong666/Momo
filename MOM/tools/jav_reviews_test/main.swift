import Foundation

let fixture = """
<html><body>
<ol class="review-list" id="video-review-list">
<li class="review-item"><p class="review-item__content">第一条回退评论</p><div><span class="review-author">fa***l</span><time datetime="2026-10-01">2026年10月1日</time><span class="review-rating">4.5</span><span class="vote-count">7</span></div></li>
</ol>
<script type="application/json" id="static-reviews-json">[{"reviewId":"1001","author":"w1***5","rating":5,"likeCount":382,"content":"LTX分享 ed2k://|file|demo.mp4|123|ABC|/","date":"2026-10-27"},{"reviewId":"1002","author":"ke***x","rating":4.5,"likeCount":3,"content":"第二条源站评论","date":"2024-03-21"},{"reviewId":"1001","author":"dup","rating":1,"likeCount":0,"content":"重复评论","date":"2024-03-20"}]</script>
</body></html>
"""

let reviews = JavRankingReviewsParser.parse(fixture)
precondition(reviews.count == 2, "应解析 2 条去重评论，实际 \(reviews.count)")
precondition(reviews[0].id == "1001")
precondition(reviews[0].author == "w1***5")
precondition(reviews[0].rating == 5)
precondition(reviews[0].likes == 382)
precondition(reviews[0].date == "2026-10-27")
precondition(reviews[0].content.contains("ed2k://"))
precondition(reviews[1].rating == 4.5)
precondition(reviews[1].likes == 3)

let fallback = JavRankingReviewsParser.parse("<li class=\"review-item\"><p class=\"review-item__content\">回退评论</p><span class=\"review-author\">fa***l</span><time datetime=\"2026-10-01\">2026年10月1日</time><span class=\"review-rating\">4.5</span><span class=\"vote-count\">7</span></li>")
precondition(fallback.count == 1, "回退解析应得到 1 条")
precondition(fallback[0].author == "fa***l" && fallback[0].rating == 4.5 && fallback[0].likes == 7)

let empty = JavRankingReviewsParser.parse("<html><body>没有评论</body></html>")
precondition(empty.isEmpty)
print("jav_reviews_test PASS count=\(reviews.count) fallback=\(fallback.count)")
