# claude-agy-delegate

Skill cho Claude Code: Claude làm bộ não — lập brief, giao việc cho **Gemini 4 Hydrogen** qua CLI `agy`, tự chọn effort (low → xhigh), tự nghiệm thu (diff, test, design review) và gửi vòng sửa đến khi đạt.

## Yêu cầu
- Claude Code
- `agy` (Antigravity CLI) đã đăng nhập, có model `gemini-4-hydrogen-*` (`agy models`)
- Khuyến nghị: plugin `superpowers`, `ponytail`; skill `impeccable` cho cả Claude và agy; plugin `design` cho Claude (task UI)

## Cài đặt

Cách 1 — plugin (cập nhật được bằng `claude plugin update`):
```
claude plugin marketplace add miyxotkem/claude-agy-delegate
claude plugin install agy-delegate@agy-delegate
```

Cách 2 — chép thẳng skill:
```
git clone https://github.com/miyxotkem/claude-agy-delegate
cp -r claude-agy-delegate/skills/agy-delegate ~/.claude/skills/
```

Khởi động lại Claude Code sau khi cài.

## Dùng
```
/agy-delegate
Task: <làm gì>
Repo: <đường dẫn, bỏ trống = folder hiện tại>
Ràng buộc: <tuỳ chọn>
Xong khi: <tuỳ chọn>
```
Gọn nhất: `/agy-delegate thêm phân trang cho /api/movies`

## Quy trình
1. Chốt phạm vi + tiêu chí nghiệm thu
2. Chọn effort (`gemini-4-hydrogen-low|medium|high|xhigh`), tự leo thang sau 2 vòng hỏng
3. Checkpoint git → viết brief `.agy/brief-*.md` → `agy -p ... --mode auto`
4. Nghiệm thu: đọc diff, tự chạy test; task UI thêm design critique + accessibility review
5. Tối đa 3 vòng sửa (`agy -r <id>`), quá thì dừng và báo
6. Báo cáo: đạt/chưa, effort, số vòng, bằng chứng

Chi tiết: [skills/agy-delegate/SKILL.md](skills/agy-delegate/SKILL.md)
