#!/bin/zsh
set -u
base_dir="${0:A:h}"
print 'Mac에서 마일리지 캐치 방을 열어 두세요.'
print '지정한 방의 말풍선을 직접 읽습니다. 첫 검증 후 매일 09시·15시·21시에 실행합니다.'
print '이미 예약된 경우에는 지금 한 번 읽습니다.'
exec /usr/bin/python3 "$base_dir/manage.py" verify-enable
