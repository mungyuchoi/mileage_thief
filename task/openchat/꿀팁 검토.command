#!/bin/zsh
set -eu
base_dir="${0:A:h}"
installed="$HOME/Library/Application Support/MileCatchOpenChat"
for script in "$base_dir/review_ui.py" "$installed/review_ui.py" "$installed/bin/review_ui.py"; do
  if [[ -r "$script" && -r "${script:h}/review.py" ]]; then
    exec /usr/bin/python3 "$script" "$@"
  fi
done
print -u2 "검토 프로그램을 찾지 못했습니다. 마일캐치 오픈채팅 검토 도구를 설치해 주세요."
exit 1
