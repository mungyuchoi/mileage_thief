# 마일캐치 공유 링크

2026-12-16부터 신규 앱 공유는 `https://milecatch.com`을 사용한다. 신규 빌드에 Branch SDK, Branch 키, `app.link` 도메인 연결은 포함되지 않는다. 기존 Branch 단축 주소의 목적지는 이 변경으로 복원되지 않는다.

| 공유 대상 | 웹과 앱의 공통 경로 |
| --- | --- |
| 모두의 여행 지도 | `/trips` (카카오톡 웹 진입) |
| 앱 안내 | `/s/app` |
| 게시글 및 댓글 | `/posts/{boardId}/{postId}?date=YYYYMMDD&comment={commentId}` |
| 공개 여행 | `/trips/{id}` |
| 콘테스트 | `/s/contests/{id}` |
| 상품권 특가 | `/s/giftcard-deals/{id}` |

게시글은 로그인 후 열람 권한을 확인한다. 댓글 정보는 선택 사항이다. 공개 여행은 앱에서 여행 기능을 사용할 수 없는 경우 웹으로 연다. 웹 전용 `/travel`과 로그인 콜백은 공유 링크에서 제외한다. 비공개 여행, 사용자 UID, 개인 응시 기록, 로그인 토큰을 링크에 넣지 않는다.

## 앱 및 웹 설정

- Flutter의 `MilecatchLink`가 주소를 생성하고 허용된 경로와 인자를 검사한다. 앱 시작 시 첫 홈 화면에서 `milecatch/app_links` 채널로 보류한 링크를 가져오고, 실행 중에는 `openLink`로 전달한다.
- iOS `Runner.entitlements`에는 `applinks:milecatch.com`을 사용한다. 웹의 [AASA](https://milecatch.com/.well-known/apple-app-site-association)에 기존 팀과 새 팀을 모두 넣었다. 도메인 권한이 없는 기존 설치본은 업데이트가 필요하다.
- Android는 [assetlinks.json](https://milecatch.com/.well-known/assetlinks.json)에 Firebase와 기존 공유 도메인에서 확인된 배포용 SHA-256 지문을 사용한다. 로컬 APK의 업로드 서명과 디버그 서명에는 권한을 부여하지 않는다.
- 앱이 열리지 않으면 웹에서 게시글과 공개 여행을 보거나, 공유 안내 화면에서 앱 열기와 설치를 선택할 수 있다. 설치 후 원래 링크를 다시 누른다. 웹의 앱 열기 버튼은 `milecatch://open/…`을 사용하며 Android는 마일캐치 패키지를 지정한다.
- 웹 저장소 `milecatch`의 `public/.well-known`과 `src/pages/SharedLink`에서 경로를 관리한다. 운영 워크플로는 S3에 두 파일을 JSON으로 배포하고 CloudFront 캐시를 갱신한다.

## 검증

- 앱에서 `flutter test test/milecatch_link_test.dart`, 웹에서 `node --test scripts/testSharedLinks.mjs`를 실행한다.
- 실제 배포 서명 빌드로 외부 메시지의 공유 링크를 앱 종료·실행 상태에서 각각 열어 본다. 로그인 전후 이동, 제한된 글, 잘못된 링크, 공개 취소한 여행, 앱 미설치 상태도 확인한다.
- 2026-12-16 웹 배포 후 두 연결 파일이 리디렉션 없이 HTTP 200과 JSON으로 응답했고, Apple CDN의 새 앱 식별자와 Google Digital Asset Links의 연결 상태를 확인했다.

<details>
<summary>과거 Branch 설정 이력. 신규 설치와 배포에는 사용하지 않는다.</summary>
