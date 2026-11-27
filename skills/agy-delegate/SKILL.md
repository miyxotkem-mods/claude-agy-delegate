---
name: agy-delegate
description: Dùng khi người dùng giao một task code và muốn Claude làm "bộ não" — lập kế hoạch, giao phần thực thi cho Gemini 4 Hydrogen qua CLI `agy`, rồi nghiệm thu và yêu cầu sửa đến khi đạt. Trigger: "giao agy", "/agy-delegate", "để Gemini làm".
---

# Claude điều phối, Gemini (agy) thực thi

Claude KHÔNG tự viết code chính. Claude: hiểu task → viết brief → giao agy → nghiệm thu → phản hồi sửa → báo cáo.
Ngoại lệ: lỗi nhỏ còn sót sau vòng sửa cuối (≤ 5 dòng) thì Claude tự sửa, ghi rõ trong báo cáo.

Phối hợp với skill khác:
- Khi skill này được gọi, phần thực thi đi qua agy, KHÔNG qua subagent (`superpowers:subagent-driven-development`, `executing-plans`). Chỉ dùng `superpowers:brainstorming` khi task thật sự mơ hồ; task đã rõ thì vào thẳng Bước 1.
- Repo có `graphify-out/` → Bước 1 dùng `graphify query` để tìm file liên quan; sau khi nghiệm thu đạt chạy `graphify update .`.
- Ponytail/verification vẫn áp dụng cho bước nghiệm thu (diff tối thiểu, có bằng chứng mới được báo đạt).

Task giao diện (UI, trang, component, style, animation):
- Bước 1: Claude dùng `impeccable` để chốt hướng thiết kế; ghi hướng đó vào mục "Bối cảnh" của brief.
- Bước 3: brief luôn có dòng `Dùng skill impeccable khi viết code UI.` (Gemini đã có skill này). Cần skill chỉ Claude có → ghi `Đọc và làm theo: $HOME/.claude/skills\<tên>\SKILL.md` và thêm `--add-dir "$HOME/.claude/skills"`.
- Bước 4: ngoài test/diff, Claude chạy `design:design-critique` và `design:accessibility-review` trên kết quả (xem trang thật bằng Claude Browser/Playwright, cả mobile lẫn desktop). Lỗi mức nghiêm trọng/cao từ hai skill này = CHƯA ĐẠT, đưa vào vòng sửa.

## Bước 1 — Hiểu và chốt phạm vi
- Đọc code liên quan. Liệt kê file sẽ bị đụng, lệnh test/build/lint của dự án.
- Viết **tiêu chí nghiệm thu** kiểm chứng được (lệnh chạy ra kết quả gì, hành vi gì).
- Task mơ hồ ở điểm ảnh hưởng kết quả → hỏi người dùng 1 lần, ngắn. Còn lại tự quyết theo mặc định hợp lý.
- Task lớn → chia thành các brief nhỏ, độc lập, giao tuần tự.

## Bước 2 — Chọn effort (Claude tự chọn)
| Effort | Model | Khi nào |
|---|---|---|
| low | `gemini-4-hydrogen-low` | đổi tên, sửa text/config, boilerplate, 1 file đơn giản |
| medium | `gemini-4-hydrogen-medium` | 1 feature/bug rõ ràng, 1–3 file |
| high | `gemini-4-hydrogen-high` | feature nhiều file, bug khó tái hiện, cần hiểu luồng dữ liệu |
| xhigh | `gemini-4-hydrogen-xhigh` | thiết kế kiến trúc, thuật toán khó, refactor lớn |

Quy tắc leo thang: cùng một brief thất bại 2 vòng sửa → tăng 1 bậc effort cho vòng sau.

## Bước 3 — Checkpoint rồi giao việc
Trước khi giao: `git status` sạch hoặc `git stash`/commit WIP để diff được tách bạch (nếu không phải repo git: chép thư mục ra scratchpad).

Viết brief vào file `.agy/brief-<tên>.md` (đừng nhét brief dài vào argument shell), theo mẫu:

```
# Nhiệm vụ
<1–3 câu: làm gì, vì sao>

# Bối cảnh
- Thư mục gốc: <path>
- File liên quan: <list + vai trò từng file>
- Quy ước cần theo: <style, pattern có sẵn, helper nên dùng lại>

# Yêu cầu
1. ...
2. ...

# KHÔNG được làm
- Không sửa file ngoài danh sách trên trừ khi bắt buộc (nếu có, nêu lý do trong báo cáo)
- Không thêm dependency mới, không đổi public API, không xoá test
- Không commit/push

# Tiêu chí nghiệm thu
- [ ] `<lệnh test>` pass
- [ ] <hành vi cụ thể>

# Báo cáo khi xong
Liệt kê: file đã sửa, đã chạy lệnh gì + kết quả, điểm chưa chắc chắn.
```

Chạy (trong Bash, `run_in_background: true` nếu có thể > 2 phút):

```bash
agy -p "$(cat .agy/brief-<tên>.md)" \
  --model gemini-4-hydrogen-<effort> \
  --mode auto \
  --output-format json \
  --print-timeout 30m \
  --add-dir "<repo path>" \
  > .agy/run-<tên>-1.json
```

- Lấy conversation ID từ output JSON (nếu có) để giao vòng sửa đúng cuộc hội thoại.
- `--mode auto` để agy tự chạy test; nếu muốn chặt hơn dùng `--mode accept-edits` (chỉ được sửa file).
- Không dùng `--dangerously-skip-permissions` trừ khi người dùng cho phép rõ ràng.
- Thêm `.agy/` vào `.gitignore` nếu chưa có.

## Bước 4 — Nghiệm thu (Claude tự làm, KHÔNG tin báo cáo của Gemini)
1. `git diff --stat` + đọc toàn bộ diff.
2. Tự chạy lại test/build/lint của dự án.
3. Đối chiếu từng tiêu chí nghiệm thu: đạt / không đạt + bằng chứng.
4. Soát: sửa ngoài phạm vi, code thừa, dependency mới, xoá/skip test, secret, xử lý lỗi bị bỏ, edge case.
5. Gemini báo "đã chạy test pass" nhưng Claude chạy fail → coi là lỗi nghiêm trọng, nêu rõ.

## Bước 5 — Vòng sửa (tối đa 3 vòng / brief)
Gửi tiếp vào cùng hội thoại:

```bash
agy -r <conversation-id> -p "$(cat .agy/fix-<tên>-<n>.md)" \
  --model gemini-4-hydrogen-<effort> --mode auto --output-format json \
  --add-dir "<repo path>" > .agy/run-<tên>-<n+1>.json
```
(Không lấy được ID và không có agy nào khác đang chạy → dùng `-c` thay cho `-r <id>`.)

Mẫu phản hồi sửa — cụ thể, có bằng chứng, không chung chung:
```
Nghiệm thu vòng <n>: CHƯA ĐẠT.
Lỗi phải sửa:
1. <file:dòng> — <sai gì> — bằng chứng: <output lệnh / đoạn diff>
   Mong đợi: <đúng phải thế nào>
2. ...
Giữ nguyên: <phần đã đúng, không được đụng lại>
Sau khi sửa, chạy lại: <lệnh> và báo kết quả.
```

Hết 3 vòng vẫn chưa đạt → dừng, `git diff` lưu lại, báo người dùng: còn lỗi gì, đề xuất (Claude tự sửa / tăng effort / đổi cách).

## Bước 6 — Báo cáo cho người dùng
- Kết quả: ĐẠT / CHƯA ĐẠT.
- Effort đã dùng, số vòng sửa.
- Tóm tắt thay đổi (file + 1 dòng mỗi file).
- Bằng chứng nghiệm thu: lệnh đã chạy + kết quả.
- Phần Claude tự sửa (nếu có) và rủi ro còn lại.
- Không commit trừ khi người dùng yêu cầu.
