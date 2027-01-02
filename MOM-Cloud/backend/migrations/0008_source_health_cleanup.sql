-- MOM-Cloud v0.11.11
-- 删除经 Cloud 直连与 Browser Rendering 双重实测仍不可访问的刮削源，避免后台长期展示失效/受限条目：
-- kmib、fc2club（源站 526 回源 SSL 失效）；javlibrary、missav、r18.dev（直连与浏览器过门均持续 403/挑战页）；
-- javplaypro 仅作为 JavRanking 的播放源，不属于刮削源。
DELETE FROM source_health WHERE source_id IN ('kmib', 'fc2club', 'javlibrary', 'missav', 'r18dev', 'javplaypro');
