/* global globalThis */


/**
 * Import function triggers from their respective submodules:
 *
 * const {onCall} = require("firebase-functions/v2/https");
 * const {onDocumentWritten} = require("firebase-functions/v2/firestore");
 *
 * See a full list of supported triggers at https://firebase.google.com/docs/functions
 */

const {setGlobalOptions} = require("firebase-functions");
const {
  onDocumentCreated,
  onDocumentWritten,
} = require("firebase-functions/v2/firestore");
const {onRequest, onCall, HttpsError} = require("firebase-functions/v2/https");
const {defineSecret} = require("firebase-functions/params");
const logger = require("firebase-functions/logger");
const admin = require("firebase-admin");
const crypto = require("crypto");
const cheerio = require("cheerio");
const dns = require("dns");

// IPv6 우선 해석 시 Cloud Functions(egress IPv4 전용)에서 외부 연결이
// 10초 connect 타임아웃(UND_ERR_CONNECT_TIMEOUT)으로 멈추는 문제 방지.

dns.setDefaultResultOrder("ipv4first");

// Firebase Admin SDK 초기화
admin.initializeApp();

const APP_SCHEME = "milecatchoauth";
const OAUTH_REGION = "asia-northeast3";
const NAVER_CLIENT_ID = defineSecret("NAVER_CLIENT_ID");
const NAVER_CLIENT_SECRET = defineSecret("NAVER_CLIENT_SECRET");
const KAKAO_REST_API_KEY = defineSecret("KAKAO_REST_API_KEY");
const KAKAO_CLIENT_SECRET = defineSecret("KAKAO_CLIENT_SECRET");

/**
 * unknown 값을 안전한 문자열 ID로 변환
 * @param {unknown} value
 * @return {string}
 */
function asIdString(value) {
  if (typeof value === "string") {
    return value.trim();
  }

  if (typeof value === "number" && Number.isFinite(value)) {
    return String(value);
  }

  if (typeof value === "bigint") {
    return value.toString();
  }

  return "";
}

/**
 * optional 문자열 값을 null-safe 처리
 * @param {unknown} value
 * @return {string|null}
 */
function asOptionalString(value) {
  if (typeof value !== "string") {
    return null;
  }

  const trimmed = value.trim();
  return trimmed.length > 0 ? trimmed : null;
}

/**
 * 네이버 프로필 payload를 앱에서 쓰기 쉬운 형태로 정규화
 * @param {Object} payload
 * @return {Object}
 */
function normalizeNaverProfile(payload) {
  return {
    id: asIdString(payload.id),
    email: asOptionalString(payload.email),
    nickname: asOptionalString(payload.nickname),
    name: asOptionalString(payload.name),
    profileImage: asOptionalString(payload.profile_image),
  };
}

/**
 * 카카오 프로필 payload를 앱에서 쓰기 쉬운 형태로 정규화
 * @param {Object} payload
 * @return {Object}
 */
function normalizeKakaoProfile(payload) {
  const kakaoAccount =
    payload && typeof payload.kakao_account === "object" &&
    payload.kakao_account !== null ?
      payload.kakao_account :
      {};
  const profile =
    kakaoAccount && typeof kakaoAccount.profile === "object" &&
    kakaoAccount.profile !== null ?
      kakaoAccount.profile :
      {};

  return {
    id: asIdString(payload.id),
    email: asOptionalString(kakaoAccount.email),
    nickname: asOptionalString(profile.nickname),
    name: asOptionalString(profile.nickname),
    profileImage: asOptionalString(profile.profile_image_url),
  };
}

/**
 * OAuth bridge query를 앱 callback URI로 변환
 * @param {Record<string, unknown>} query
 * @return {string}
 */
function buildNaverAppCallback(query) {
  const callbackUrl = new URL(`${APP_SCHEME}://oauth/naver`);

  const code = asOptionalString(query.code);
  const state = asOptionalString(query.state);
  const error = asOptionalString(query.error);
  const errorDescription = asOptionalString(query.error_description);

  if (code) {
    callbackUrl.searchParams.set("code", code);
  }

  if (state) {
    callbackUrl.searchParams.set("state", state);
  }

  if (error) {
    callbackUrl.searchParams.set("error", error);
  }

  if (errorDescription) {
    callbackUrl.searchParams.set("error_description", errorDescription);
  }

  return callbackUrl.toString();
}

/**
 * OAuth bridge query를 앱 callback URI로 변환
 * @param {string} provider
 * @param {Record<string, unknown>} query
 * @return {string}
 */
function buildOauthAppCallback(provider, query) {
  const callbackUrl = new URL(`${APP_SCHEME}://oauth/${provider}`);

  const code = asOptionalString(query.code);
  const state = asOptionalString(query.state);
  const error = asOptionalString(query.error);
  const errorDescription = asOptionalString(query.error_description);

  if (code) {
    callbackUrl.searchParams.set("code", code);
  }

  if (state) {
    callbackUrl.searchParams.set("state", state);
  }

  if (error) {
    callbackUrl.searchParams.set("error", error);
  }

  if (errorDescription) {
    callbackUrl.searchParams.set("error_description", errorDescription);
  }

  return callbackUrl.toString();
}

/**
 * boardId로 boardName을 가져오는 함수
 * @param {string} boardId - 게시판 ID
 * @return {Promise<string>} 게시판 이름
 */
async function getBoardName(boardId) {
  try {
    const snapshot = await admin.database()
        .ref(`categories/boards/${boardId}`)
        .once("value");

    if (snapshot.exists()) {
      return snapshot.val().name || "자유게시판";
    }
  } catch (error) {
    logger.error(`카테고리 정보 조회 실패: ${error.message}`);
  }

  // 기본값 반환
  const defaultBoardNames = {
    "free": "자유게시판",
    "question": "마일리지",
    "seat_share": "좌석 공유",
    "review": "항공 리뷰",
    "error_report": "오류 신고",
    "suggestion": "건의사항",
    "notice": "운영 공지사항",
  };

  return defaultBoardNames[boardId] || "자유게시판";
}

const NOTIFICATION_PREF_KEYS = {
  communityPostLike: "community_post_like",
  communityPostComment: "community_post_comment",
  communityCommentReply: "community_comment_reply",
  communityCommentLike: "community_comment_like",
};
const COMMUNITY_REGION = "asia-northeast3";

/**
 * 숫자형 값을 안전하게 number로 변환
 * @param {unknown} value
 * @return {number|null}
 */
function asOptionalNumber(value) {
  if (typeof value === "number" && Number.isFinite(value)) {
    return value;
  }
  if (typeof value === "string" && value.trim()) {
    const parsed = Number(value.replace(/,/g, ""));
    return Number.isFinite(parsed) ? parsed : null;
  }
  return null;
}

/**
 * 로그인 uid를 가져오거나 실패 처리
 * @param {Object} request
 * @return {string}
 */
function requireAuthUid(request) {
  const uid = request.auth && request.auth.uid;
  if (!uid) {
    throw new HttpsError("unauthenticated", "로그인이 필요합니다.");
  }
  return uid;
}

/**
 * roles 필드에서 관리자 권한 여부 확인
 * @param {unknown} roles
 * @return {boolean}
 */
function hasAdminRole(roles) {
  if (Array.isArray(roles)) {
    return roles.some((role) => {
      const value = String(role).trim();
      return value === "admin" || value === "owner";
    });
  }
  if (roles && typeof roles === "object") {
    return roles.admin === true || roles.owner === true;
  }
  if (typeof roles === "string") {
    const value = roles.trim();
    return value === "admin" || value === "owner";
  }
  return false;
}

/**
 * 관리자 권한 확인
 * @param {string} uid
 * @return {Promise<void>}
 */
async function requireAdmin(uid) {
  const userDoc = await admin.firestore().collection("users").doc(uid).get();
  if (!hasAdminRole(userDoc.data() && userDoc.data().roles)) {
    throw new HttpsError("permission-denied", "관리자 권한이 필요합니다.");
  }
}

/**
 * 문제 선택지 표시 텍스트를 가져온다.
 * @param {Object} questionData
 * @param {string|null} choiceId
 * @return {string}
 */

const SCRAP_ALLOWED_TAGS = new Set([
  "p",
  "br",
  "img",
  "video",
  "a",
  "strong",
  "em",
  "b",
  "i",
  "ul",
  "ol",
  "li",
  "blockquote",
  "h2",
  "h3",
  "h4",
]);
const SCRAP_NAVER = "naver_blog";
const SCRAP_NAVER_CAFE = "naver_cafe";
const SCRAP_AAGAG = "aagag_issue";
const SCRAP_MAX_COMMUNITY_LABELS = 5;

/**
 * 스크랩 sourceType을 서버 표준 값으로 정규화한다.
 * @param {unknown} value
 * @return {string|null}
 */
function normalizeScrapSourceValue(value) {
  const raw = asOptionalString(value);
  if (!raw) return null;
  const normalized = raw.toLowerCase().replace(/-/g, "_");
  if (normalized === "naver" || normalized === SCRAP_NAVER) {
    return SCRAP_NAVER;
  }
  if (
    normalized === "cafe" ||
    normalized === "naver_cafe" ||
    normalized === SCRAP_NAVER_CAFE
  ) {
    return SCRAP_NAVER_CAFE;
  }
  if (
    normalized === "aagag" ||
    normalized === "aggag" ||
    normalized === SCRAP_AAGAG
  ) {
    return SCRAP_AAGAG;
  }
  return null;
}

/**
 * URL path segment를 가능한 만큼 디코딩한다.
 * @param {string} value
 * @return {string}
 */
function decodeScrapPathPart(value) {
  try {
    return decodeURIComponent(value);
  } catch (error) {
    return value;
  }
}

/**
 * 네이버 카페 구형 query key들을 순서대로 찾는다.
 * @param {URLSearchParams} params
 * @param {string[]} keys
 * @return {string}
 */
function naverCafeQueryParam(params, keys) {
  for (const key of keys) {
    const value = asOptionalString(params.get(key));
    if (value) return value;
  }
  return "";
}

/**
 * 네이버 카페 URL에서 카페 id/url과 글 번호를 뽑는다.
 * @param {string} url
 * @return {{cafeId: string, articleId: string, useCafeId: boolean}|null}
 */
function parseNaverCafeUrlParts(url) {
  let parsed;
  try {
    parsed = new URL(url);
  } catch (error) {
    return null;
  }

  const cafeIdFromQuery = naverCafeQueryParam(parsed.searchParams, [
    "clubid",
    "clubId",
    "cafeId",
    "search.clubid",
    "search.clubId",
  ]);
  const articleIdFromQuery = naverCafeQueryParam(parsed.searchParams, [
    "articleid",
    "articleId",
    "search.articleid",
    "search.articleId",
  ]);
  if (cafeIdFromQuery && articleIdFromQuery) {
    return {
      cafeId: cafeIdFromQuery,
      articleId: articleIdFromQuery,
      useCafeId: true,
    };
  }

  const parts = parsed.pathname.split("/").filter((part) => part);
  const useCafeIdQuery =
    (asOptionalString(parsed.searchParams.get("useCafeId")) || "")
        .toLowerCase();
  const queryForcesCafeUrl = useCafeIdQuery === "false" ||
    useCafeIdQuery === "0";

  const routePatterns = [
    {prefix: ["web", "cafes"], cafeIndex: 2, articleIndex: 4},
    {prefix: ["app", "cafes"], cafeIndex: 2, articleIndex: 4},
    {prefix: ["cafes"], cafeIndex: 1, articleIndex: 3},
  ];
  for (const pattern of routePatterns) {
    const matches = pattern.prefix.every((part, index) => {
      return parts[index] === part;
    });
    if (
      matches &&
      parts[pattern.cafeIndex] &&
      parts[pattern.articleIndex] &&
      parts[pattern.articleIndex - 1] === "articles"
    ) {
      const cafeId = decodeScrapPathPart(parts[pattern.cafeIndex]);
      return {
        cafeId,
        articleId: parts[pattern.articleIndex],
        useCafeId: !queryForcesCafeUrl && /^\d+$/.test(cafeId),
      };
    }
  }

  if (parts.length >= 2 && /^\d+$/.test(parts[1])) {
    const cafeId = decodeScrapPathPart(parts[0]);
    return {
      cafeId,
      articleId: parts[1],
      useCafeId: /^\d+$/.test(cafeId),
    };
  }

  return null;
}

/**
 * URL을 지원 소스에 맞게 검증하고 정규화한다.
 * @param {unknown} rawUrl
 * @param {unknown} rawSourceType
 * @return {{normalizedUrl: string, sourceType: string, accessUrl: string}}
 */
function normalizeScrapUrl(rawUrl, rawSourceType) {
  let value = asOptionalString(rawUrl);
  if (!value) {
    throw new HttpsError("invalid-argument", "URL을 입력해주세요.");
  }
  if (!/^https?:\/\//i.test(value)) {
    value = `https://${value}`;
  }

  let parsed;
  try {
    parsed = new URL(value);
  } catch (error) {
    throw new HttpsError("invalid-argument", "URL 형식이 올바르지 않습니다.");
  }

  parsed.protocol = "https:";
  parsed.hash = "";
  const host = parsed.hostname.toLowerCase().replace(/^www\./, "");
  let sourceType = normalizeScrapSourceValue(rawSourceType);
  let accessUrl = "";

  if (host === "m.blog.naver.com" || host === "blog.naver.com") {
    if (sourceType && sourceType !== SCRAP_NAVER) {
      throw new HttpsError(
          "invalid-argument",
          "선택한 소스와 URL 도메인이 일치하지 않습니다.",
      );
    }
    sourceType = SCRAP_NAVER;
    const pathParts = parsed.pathname.split("/").filter((part) => part);
    let blogId = parsed.searchParams.get("blogId");
    let logNo = parsed.searchParams.get("logNo");
    if (!blogId && !logNo && pathParts.length >= 2) {
      blogId = decodeURIComponent(pathParts[0]);
      logNo = pathParts[1];
    }
    if (blogId && logNo) {
      parsed.hostname = "m.blog.naver.com";
      parsed.pathname = `/${encodeURIComponent(blogId)}/${logNo}`;
      parsed.search = "";
    }
  } else if (host === "cafe.naver.com" || host === "m.cafe.naver.com") {
    if (sourceType && sourceType !== SCRAP_NAVER_CAFE) {
      throw new HttpsError(
          "invalid-argument",
          "선택한 소스와 URL 도메인이 일치하지 않습니다.",
      );
    }
    sourceType = SCRAP_NAVER_CAFE;
    const cafeAccessToken = asOptionalString(parsed.searchParams.get("art"));
    const cafeParts = parseNaverCafeUrlParts(parsed.toString());
    if (cafeParts) {
      parsed.hostname = "m.cafe.naver.com";
      if (cafeParts.useCafeId) {
        parsed.pathname = "/ArticleRead.nhn";
        parsed.search = "";
        parsed.searchParams.set("clubid", cafeParts.cafeId);
        parsed.searchParams.set("articleid", cafeParts.articleId);
      } else {
        parsed.pathname = `/${encodeURIComponent(cafeParts.cafeId)}` +
          `/${cafeParts.articleId}`;
        parsed.search = "";
      }
      if (cafeAccessToken) {
        const parsedAccessUrl = new URL(parsed.toString());
        parsedAccessUrl.searchParams.set("art", cafeAccessToken);
        accessUrl = parsedAccessUrl.toString();
      }
    }
  } else if (host === "naver.me") {
    if (sourceType !== SCRAP_NAVER && sourceType !== SCRAP_NAVER_CAFE) {
      throw new HttpsError(
          "invalid-argument",
          "naver.me 단축 URL은 블로그 또는 카페 소스를 선택해주세요.",
      );
    }
  } else if (host === "aagag.com") {
    if (sourceType && sourceType !== SCRAP_AAGAG) {
      throw new HttpsError(
          "invalid-argument",
          "선택한 소스와 URL 도메인이 일치하지 않습니다.",
      );
    }
    sourceType = SCRAP_AAGAG;
    if (!parsed.pathname.startsWith("/issue")) {
      throw new HttpsError(
          "invalid-argument",
          "AAGAG 이슈 URL만 지원합니다.",
      );
    }
  } else {
    throw new HttpsError(
        "invalid-argument",
        "네이버 블로그, 네이버 카페 또는 AAGAG URL만 지원합니다.",
    );
  }

  if (!sourceType) {
    throw new HttpsError("invalid-argument", "지원하지 않는 스크랩 소스입니다.");
  }

  return {
    normalizedUrl: parsed.toString(),
    sourceType,
    accessUrl: accessUrl || parsed.toString(),
  };
}

/**
 * 스크랩 fetch 요청 헤더를 만든다.
 * @param {string} sourceType
 * @return {Record<string, string>}
 */
function scrapRequestHeaders(sourceType) {
  const headers = {
    "User-Agent": [
      "Mozilla/5.0 (Linux; Android 10; Mobile)",
      "AppleWebKit/537.36 (KHTML, like Gecko)",
      "Chrome/126.0.0.0 Mobile Safari/537.36",
    ].join(" "),
    "Accept-Language": "ko-KR,ko;q=0.9,en-US;q=0.8,en;q=0.7",
  };
  if (sourceType === SCRAP_NAVER) {
    headers.Referer = "https://m.blog.naver.com/";
  }
  if (sourceType === SCRAP_NAVER_CAFE) {
    headers.Referer = "https://cafe.naver.com/";
  }
  if (sourceType === SCRAP_AAGAG) {
    headers.Referer = "https://aagag.com/";
  }
  return headers;
}

/**
 * 원격 HTML과 최종 redirect URL을 가져온다.
 * @param {string} url
 * @param {string} sourceType
 * @return {Promise<{html: string, finalUrl: string}>}
 */
async function fetchScrapPage(url, sourceType) {
  const response = await globalThis.fetch(url, {
    headers: scrapRequestHeaders(sourceType),
  });
  if (!response.ok) {
    throw new HttpsError(
        "unavailable",
        `원문을 가져오지 못했습니다. (${response.status})`,
    );
  }
  return {
    html: await response.text(),
    finalUrl: response.url || url,
  };
}

/**
 * 원격 HTML을 가져온다.
 * @param {string} url
 * @param {string} sourceType
 * @return {Promise<string>}
 */
async function fetchScrapHtml(url, sourceType) {
  const page = await fetchScrapPage(url, sourceType);
  return page.html;
}

/**
 * 네이버 데스크톱 프레임 URL이면 실제 본문 HTML을 추가로 가져온다.
 * @param {string} html
 * @param {string} url
 * @param {string} sourceType
 * @return {Promise<string>}
 */
async function resolveScrapHtmlForParsing(html, url, sourceType) {
  if (sourceType === SCRAP_NAVER_CAFE) {
    if (
      html.includes("CafeViewer") ||
      html.includes("ArticleContentBox") ||
      html.includes("id=\"tbody\"")
    ) {
      return html;
    }

    const $ = cheerio.load(html);
    const frameSrc = $("iframe#cafe_main, iframe[name='cafe_main']")
        .first()
        .attr("src");
    if (!frameSrc) return html;
    const frameUrl = new URL(frameSrc, url).toString();
    return fetchScrapHtml(frameUrl, sourceType);
  }

  if (sourceType !== SCRAP_NAVER || html.includes("se-main-container")) {
    return html;
  }
  const redirectMatch = html.match(
      /top\.location\.replace\(['"]([^'"]+)['"]\)/,
  );
  if (redirectMatch) {
    const redirectUrl = redirectMatch[1].replace(/\\\//g, "/");
    return fetchScrapHtml(new URL(redirectUrl, url).toString(), sourceType);
  }
  const $ = cheerio.load(html);
  const frameSrc = $("iframe#mainFrame").attr("src");
  if (!frameSrc) return html;
  const frameUrl = new URL(frameSrc, url).toString();
  return fetchScrapHtml(frameUrl, sourceType);
}

/**
 * 텍스트를 공백 정리해서 가져온다.
 * @param {unknown} value
 * @return {string}
 */
function cleanScrapText(value) {
  return String(value || "").replace(/\s+/g, " ").trim();
}

/**
 * HTML attribute/text 출력용 escape.
 * @param {string} value
 * @return {string}
 */
function escapeScrapHtml(value) {
  return String(value || "")
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
}

/**
 * 안전한 http(s) URL만 반환한다.
 * @param {unknown} value
 * @param {string|null} baseUrl
 * @return {string}
 */
function safeScrapUrl(value, baseUrl = null) {
  const raw = asOptionalString(value);
  if (!raw) return "";
  try {
    const parsed = baseUrl ? new URL(raw, baseUrl) : new URL(raw);
    if (parsed.protocol !== "http:" && parsed.protocol !== "https:") {
      return "";
    }
    parsed.hash = "";
    return parsed.toString();
  } catch (error) {
    return "";
  }
}

/**
 * 스크랩 본문 HTML을 Flutter 렌더링에 맞는 최소 태그로 정리한다.
 * @param {string} html
 * @param {string} baseUrl
 * @return {string}
 */
function sanitizeScrapHtml(html, baseUrl) {
  if (!html) return "";
  const $ = cheerio.load(`<div id="scrap-root">${html}</div>`, {
    decodeEntities: false,
  });
  const $root = $("#scrap-root");

  $root.find("script, style").remove();
  $root.contents().filter((index, node) => node.type === "comment").remove();
  $root.find("*").contents()
      .filter((index, node) => node.type === "comment")
      .remove();

  for (const node of $root.find("*").toArray()) {
    const tagName = String(node.tagName || "").toLowerCase();
    if (!SCRAP_ALLOWED_TAGS.has(tagName)) {
      $(node).replaceWith($(node).contents());
    }
  }

  for (const node of $root.find("*").toArray()) {
    const tagName = String(node.tagName || "").toLowerCase();
    const $node = $(node);

    if (tagName === "a") {
      const href = safeScrapUrl($node.attr("href"), baseUrl);
      if (!href) {
        $node.replaceWith($node.contents());
        continue;
      }
      const title = cleanScrapText($node.attr("title"));
      $node.attr({});
      $node.attr("href", href);
      if (title) $node.attr("title", title.slice(0, 200));
      continue;
    }

    if (tagName === "img") {
      const src = safeScrapUrl($node.attr("src"), baseUrl);
      if (!src) {
        $node.remove();
        continue;
      }
      const alt = cleanScrapText($node.attr("alt"));
      $node.attr({});
      $node.attr("src", src);
      if (alt) $node.attr("alt", alt.slice(0, 200));
      continue;
    }

    if (tagName === "video") {
      const src = safeScrapUrl(
          $node.attr("src") || $node.find("source").first().attr("src"),
          baseUrl,
      );
      if (!src) {
        $node.remove();
        continue;
      }
      const poster = safeScrapUrl($node.attr("poster"), baseUrl);
      $node.attr({});
      $node.attr("src", src);
      if (poster) $node.attr("poster", poster);
      continue;
    }

    $node.attr({});
  }

  $root.find("p").each((index, node) => {
    const $node = $(node);
    if (
      !cleanScrapText($node.text()) &&
      $node.find("img, video").length === 0
    ) {
      $node.remove();
    }
  });

  return ($root.html() || "").trim();
}

/**
 * 네이버 블로그 HTML을 게시글 데이터로 파싱한다.
 * @param {string} html
 * @param {string} sourceUrl
 * @return {Object}
 */
function parseNaverBlogScrap(html, sourceUrl) {
  const $ = cheerio.load(html, {decodeEntities: false});
  let title = cleanScrapText($(".se-title-text .se-text-paragraph span")
      .first()
      .text());
  if (!title) {
    title = cleanScrapText($("meta[property='og:title']").attr("content"));
  }
  const scrapedAuthor = cleanScrapText($(".blog_author .ell").first().text());
  const scrapedAuthorFallback = cleanScrapText($(".writer .nick a")
      .first()
      .text());
  const scrapedDateText = cleanScrapText(
      $(".blog_date, .se_publishDate").first().text(),
  );
  let contentHtml = $(".se-main-container").first().html() || "";
  if (!contentHtml) {
    contentHtml = $("article, #postViewArea, .se_component_wrap")
        .first()
        .html() || "";
  }

  const content$ = cheerio.load(contentHtml, {decodeEntities: false}, false);
  content$("img").each((index, img) => {
    const $img = content$(img);
    let src = $img.attr("data-lazy-src") ||
      $img.attr("data-src") ||
      $img.attr("src") ||
      "";
    const $parent = $img.parent("[data-linkdata]");
    if (!src && $parent.length > 0) {
      try {
        const raw = String($parent.attr("data-linkdata") || "")
            .replace(/&quot;/g, "\"");
        const data = JSON.parse(raw);
        src = data.src || "";
      } catch (error) {
        src = "";
      }
    }
    src = safeScrapUrl(src, sourceUrl);
    if (src) $img.attr("src", src);
    if (($img.attr("alt") || "") === "") $img.removeAttr("alt");
  });
  content$("video").each((index, video) => {
    const $video = content$(video);
    const src = safeScrapUrl(
        $video.attr("src") ||
          $video.find("source").first().attr("src") ||
          $video.attr("data-gif-url"),
        sourceUrl,
    );
    const poster = safeScrapUrl($video.attr("poster"), sourceUrl);
    if (src) $video.attr("src", src);
    if (poster) $video.attr("poster", poster);
  });

  const sanitized = sanitizeScrapHtml(content$.root().html() || "", sourceUrl);
  return {
    sourceType: SCRAP_NAVER,
    title,
    scrapedAuthor: scrapedAuthor || scrapedAuthorFallback,
    scrapedDateText,
    contentHtml: sanitized,
  };
}

/**
 * 네이버 카페 본문 안의 lazy media URL을 렌더링 가능한 URL로 정리한다.
 * @param {string} contentHtml
 * @param {string} sourceUrl
 * @return {string}
 */
function normalizeNaverCafeContentMedia(contentHtml, sourceUrl) {
  const content$ = cheerio.load(contentHtml || "", {
    decodeEntities: false,
  }, false);
  content$("img").each((index, img) => {
    const $img = content$(img);
    let src = $img.attr("data-lazy-src") ||
      $img.attr("data-src") ||
      $img.attr("src") ||
      "";
    src = safeScrapUrl(src, sourceUrl);
    if (src) $img.attr("src", src);
    if (($img.attr("alt") || "") === "") $img.removeAttr("alt");
  });
  content$("video").each((index, video) => {
    const $video = content$(video);
    const src = safeScrapUrl(
        $video.attr("src") ||
          $video.find("source").first().attr("src") ||
          $video.attr("data-src"),
        sourceUrl,
    );
    const poster = safeScrapUrl($video.attr("poster"), sourceUrl);
    if (src) $video.attr("src", src);
    if (poster) $video.attr("poster", poster);
  });
  return content$.root().html() || "";
}

/**
 * 네이버 카페 timestamp를 미리보기용 한국 시간 문자열로 만든다.
 * @param {unknown} value
 * @return {string}
 */
function formatNaverCafeDateText(value) {
  const timestamp = asOptionalNumber(value);
  if (!timestamp) return "";
  try {
    return new Intl.DateTimeFormat("ko-KR", {
      timeZone: "Asia/Seoul",
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
      hour: "2-digit",
      minute: "2-digit",
    }).format(new Date(timestamp));
  } catch (error) {
    return "";
  }
}

/**
 * 네이버 카페 HTML을 게시글 데이터로 파싱한다.
 * @param {string} html
 * @param {string} sourceUrl
 * @return {Object}
 */
function parseNaverCafeScrap(html, sourceUrl) {
  const $ = cheerio.load(html, {decodeEntities: false});
  let title = cleanScrapText(
      $(".ArticleTitle .title_text, .title_area .title_text, h3.title_text")
          .first()
          .text(),
  );
  if (!title) {
    title = cleanScrapText($("meta[property='og:title']").attr("content"));
  }
  if (!title) {
    title = cleanScrapText($("title").first().text())
        .replace(/\s*:\s*네이버\s*카페\s*$/i, "")
        .trim();
  }

  const scrapedAuthor = cleanScrapText(
      $(".WriterInfo .nickname, .nick_box .nickname, .article_writer .nickname")
          .first()
          .text(),
  );
  const scrapedDateText = cleanScrapText(
      $(".ArticleContentBox .date, .article_info .date, .date")
          .first()
          .text(),
  );
  let contentHtml = $("div.content.CafeViewer").first().html() || "";
  if (!contentHtml) {
    contentHtml = $(".CafeViewer").first().html() || "";
  }
  if (!contentHtml) {
    contentHtml = $("#tbody, .article_viewer, .ArticleContentBox, " +
      ".se-main-container")
        .first()
        .html() || "";
  }

  const normalizedContent = normalizeNaverCafeContentMedia(
      contentHtml,
      sourceUrl,
  );
  const sanitized = sanitizeScrapHtml(normalizedContent, sourceUrl);
  return {
    sourceType: SCRAP_NAVER_CAFE,
    title,
    scrapedAuthor,
    scrapedDateText,
    contentHtml: sanitized,
  };
}

/**
 * 네이버 카페 API 응답을 게시글 데이터로 파싱한다.
 * @param {Object} result
 * @param {string} sourceUrl
 * @return {Object}
 */
function parseNaverCafeApiScrap(result, sourceUrl) {
  const article = result.article || {};
  const writer = article.writer || {};
  const title = cleanScrapText(article.subject || result.subject);
  const scrapedAuthor = cleanScrapText(
      writer.nick ||
      writer.nickname ||
      writer.id,
  );
  const scrapedDateText = formatNaverCafeDateText(article.writeDate);
  const contentHtml = article.contentHtml ||
    article.contentHTML ||
    result.contentHtml ||
    "";
  const normalizedContent = normalizeNaverCafeContentMedia(
      contentHtml,
      sourceUrl,
  );
  const sanitized = sanitizeScrapHtml(normalizedContent, sourceUrl);
  return {
    sourceType: SCRAP_NAVER_CAFE,
    title,
    scrapedAuthor,
    scrapedDateText,
    contentHtml: sanitized,
  };
}

/**
 * 모바일 네이버 카페 SPA가 내부에서 사용하는 글 API를 호출한다.
 * @param {string} sourceUrl
 * @return {Promise<Object|null>}
 */
async function fetchNaverCafeApiScrap(sourceUrl) {
  const cafeParts = parseNaverCafeUrlParts(sourceUrl);
  if (!cafeParts) return null;

  const apiUrl = new URL(
      "https://article.cafe.naver.com/gw/v4/cafes/" +
      `${encodeURIComponent(cafeParts.cafeId)}/articles/` +
      `${encodeURIComponent(cafeParts.articleId)}`,
  );
  if (!cafeParts.useCafeId) {
    apiUrl.searchParams.set("useCafeId", "false");
  }
  try {
    const accessUrl = new URL(sourceUrl);
    const cafeAccessToken = asOptionalString(
        accessUrl.searchParams.get("art"),
    );
    if (cafeAccessToken) {
      apiUrl.searchParams.set("art", cafeAccessToken);
    }
  } catch (error) {
    // sourceUrl은 이미 앞단에서 검증되지만, API fallback은 실패해도 HTML 파싱을 유지한다.
  }

  const response = await globalThis.fetch(apiUrl.toString(), {
    headers: {
      ...scrapRequestHeaders(SCRAP_NAVER_CAFE),
      Accept: "application/json, text/plain, */*",
      Referer: sourceUrl,
    },
  });
  if (!response.ok) {
    logger.warn("네이버 카페 API 스크랩 요청 실패", {
      status: response.status,
      sourceUrl,
    });
    return null;
  }

  let data;
  try {
    data = await response.json();
  } catch (error) {
    logger.warn("네이버 카페 API 응답 JSON 파싱 실패", {sourceUrl});
    return null;
  }
  const result = data.result || data;
  if (!result.article) return null;
  return parseNaverCafeApiScrap(result, sourceUrl);
}

/**
 * AAGAG media id를 HTML에 넣어도 되는 짧은 토큰으로 제한한다.
 * @param {unknown} value
 * @return {string}
 */
function safeAagagMediaId(value) {
  const raw = asOptionalString(value);
  return raw && /^[A-Za-z0-9_-]+$/.test(raw) ? raw : "";
}

/**
 * AAGAG [sTag] payload가 mp4 렌더링 대상인지 확인한다.
 * @param {Object} data
 * @return {boolean}
 */
function isAagagVideoPayload(data) {
  return Boolean(
      data.mp4_byte ||
      data.mp4_seq ||
      data.mp4_width ||
      data.mp4_height ||
      data.codec ||
      data.audio,
  );
}

/**
 * AAGAG [sTag] 미디어 payload를 Flutter HTML 태그로 바꾼다.
 * @param {string} text
 * @return {string}
 */
function replaceAagagSTags(text) {
  return String(text || "").replace(
      /\[sTag\]\s*(\{[\s\S]*?\})\s*\[\/sTag\]/g,
      (match, payload) => {
        try {
          const data = JSON.parse(payload);
          const mediaId = safeAagagMediaId(data.q);
          if (data.m !== "img" || !mediaId) {
            return "";
          }
          if (isAagagVideoPayload(data)) {
            return [
              `<video src="https://i.aagag.com/${mediaId}.mp4" `,
              `poster="https://i.aagag.com/o/${mediaId}.jpg"></video>`,
            ].join("");
          }
          return `<img src="https://i.aagag.com/o/${mediaId}.webp">`;
        } catch (error) {
          return "";
        }
      },
  );
}

/**
 * AAGAG 이슈 HTML을 게시글 데이터로 파싱한다.
 * @param {string} html
 * @param {string} sourceUrl
 * @return {Object}
 */
function parseAagagScrap(html, sourceUrl) {
  const $ = cheerio.load(html, {decodeEntities: false});
  let title = cleanScrapText($("h1.title").first().text());
  if (!title) {
    title = cleanScrapText($("meta[property='og:title']").attr("content"));
  }
  const scrapedAuthor = cleanScrapText($("#top_menu .member").first().text());
  let scrapedDateText = cleanScrapText($(".taa_other_info .odate")
      .first()
      .text());
  if (!scrapedDateText) {
    scrapedDateText = cleanScrapText(
        $("meta[property='og:article:published_time']").attr("content"),
    );
  }
  let contentHtml = $("#vContent").first().html() || "";

  if (!contentHtml || !contentHtml.includes("<img")) {
    for (const script of $("script").toArray()) {
      const text = $(script).text() || "";
      const match = text.match(/AAGAG_AA\.content\s*=\s*"([\s\S]*?)";/);
      if (!match) continue;
      try {
        contentHtml = JSON.parse(`"${match[1]}"`);
      } catch (error) {
        contentHtml = match[1].replace(/\\"/g, "\"");
      }
      contentHtml = replaceAagagSTags(contentHtml);
      break;
    }
  }

  const sanitized = sanitizeScrapHtml(contentHtml, sourceUrl);
  return {
    sourceType: SCRAP_AAGAG,
    title,
    scrapedAuthor,
    scrapedDateText,
    contentHtml: sanitized,
  };
}

/**
 * 스크랩 본문 미디어 개수를 센다.
 * @param {string} html
 * @return {{images: number, videos: number, links: number}}
 */
function countScrapMedia(html) {
  const $ = cheerio.load(html || "", {decodeEntities: false}, false);
  return {
    images: $("img").length,
    videos: $("video").length,
    links: $("a").length,
  };
}

/**
 * 미리보기 HTML을 만든다.
 * @param {Object} parsed
 * @param {string} sourceUrl
 * @return {string}
 */
function buildScrapPreviewHtml(parsed, sourceUrl) {
  const meta = [parsed.scrapedAuthor, parsed.scrapedDateText]
      .filter((item) => item)
      .join(" · ");
  const escapedMeta = escapeScrapHtml(meta);
  const escapedSourceUrl = escapeScrapHtml(sourceUrl);
  const metaHtml = meta ?
    `<p style="margin:4px 0;color:#666;font-size:14px;">` +
      `${escapedMeta}</p>` :
    "";
  const sourceHtml = (
    parsed.sourceType === SCRAP_NAVER ||
    parsed.sourceType === SCRAP_NAVER_CAFE
  ) ?
    `<p>출처: <a href="${escapedSourceUrl}">` +
      `${escapedSourceUrl}</a></p>` :
    "";
  return [
    "<article>",
    `<h1>${escapeScrapHtml(parsed.title)}</h1>`,
    metaHtml,
    `<section>${parsed.contentHtml}</section>`,
    sourceHtml,
    "</article>",
  ].join("");
}

/**
 * 게시글 발행용 HTML을 만든다.
 * @param {Object} parsed
 * @param {string} sourceUrl
 * @return {string}
 */
function buildScrapPublishHtml(parsed, sourceUrl) {
  if (
    parsed.sourceType !== SCRAP_NAVER &&
    parsed.sourceType !== SCRAP_NAVER_CAFE
  ) {
    return parsed.contentHtml;
  }
  const sourceLabel = parsed.sourceType === SCRAP_NAVER_CAFE ?
    "네이버 카페" :
    "네이버 블로그";
  return [
    `<p>${sourceLabel} 스크랩한 게시글입니다.</p>`,
    "<p>&nbsp;</p>",
    parsed.contentHtml,
    `<p>출처: <a href="${escapeScrapHtml(sourceUrl)}">`,
    `${escapeScrapHtml(sourceUrl)}</a></p>`,
  ].join("");
}

/**
 * collectionGroup 결과에서 게시글 경로 정보를 만든다.
 * @param {FirebaseFirestore.QueryDocumentSnapshot} doc
 * @return {Object}
 */
function scrapDuplicatePostFromDoc(doc) {
  const data = doc.data() || {};
  const dateString = doc.ref.parent.parent ? doc.ref.parent.parent.id : "";
  return {
    postId: data.postId || doc.id,
    postNumber: data.postNumber || "",
    dateString,
    boardId: data.boardId || "",
    title: data.title || "",
    postPath: `posts/${dateString}/posts/${data.postId || doc.id}`,
  };
}

/**
 * 스크랩 URL 중복 확인용 단일 문서 ref를 만든다.
 * @param {string} normalizedUrl
 * @return {FirebaseFirestore.DocumentReference}
 */
function scrapSourceRef(normalizedUrl) {
  const id = crypto.createHash("sha256").update(normalizedUrl).digest("hex");
  return admin.firestore().collection("scrap_source_urls").doc(id);
}

/**
 * 스크랩 URL ledger 문서를 duplicatePost 응답으로 바꾼다.
 * @param {Object} data
 * @return {Object}
 */
function scrapDuplicatePostFromLedger(data) {
  return {
    postId: data.postId || "",
    postNumber: data.postNumber || "",
    dateString: data.dateString || "",
    boardId: data.boardId || "",
    title: data.title || "",
    postPath: data.postPath || "",
  };
}

/**
 * Firestore collectionGroup 인덱스 누락 오류 여부.
 * @param {unknown} error
 * @return {boolean}
 */
function isScrapIndexPreconditionError(error) {
  const message = error && error.message ? String(error.message) : "";
  return error && (
    error.code === 9 ||
    message.includes("FAILED_PRECONDITION")
  );
}

/**
 * 스크랩 URL ledger가 실제 게시글을 가리키는지 확인한다.
 * @param {Object} duplicatePost
 * @return {Promise<boolean>}
 */
async function scrapDuplicatePostStillExists(duplicatePost) {
  if (!duplicatePost.postPath) {
    return true;
  }
  const postDoc = await admin.firestore().doc(duplicatePost.postPath).get();
  return postDoc.exists;
}

/**
 * 동일 sourceUrl로 이미 발행된 게시글을 찾는다.
 * @param {string} normalizedUrl
 * @return {Promise<Object|null>}
 */
async function findDuplicateScrapPost(normalizedUrl) {
  const db = admin.firestore();
  const ledgerDoc = await scrapSourceRef(normalizedUrl).get();
  if (ledgerDoc.exists) {
    const duplicatePost = scrapDuplicatePostFromLedger(ledgerDoc.data() || {});
    if (await scrapDuplicatePostStillExists(duplicatePost)) {
      return duplicatePost;
    }
    await ledgerDoc.ref.delete();
    logger.warn("실제 게시글이 없는 스크랩 URL ledger를 정리했습니다.", {
      sourceUrl: normalizedUrl,
      postPath: duplicatePost.postPath,
    });
  }

  try {
    const queries = [
      db.collectionGroup("posts")
          .where("sourceUrlNormalized", "==", normalizedUrl)
          .limit(3)
          .get(),
      db.collectionGroup("posts")
          .where("sourceUrl", "==", normalizedUrl)
          .limit(3)
          .get(),
    ];
    const snapshots = await Promise.all(queries);
    for (const snapshot of snapshots) {
      for (const doc of snapshot.docs) {
        const data = doc.data() || {};
        if (data.postId || data.sourceUrl || data.sourceUrlNormalized) {
          return scrapDuplicatePostFromDoc(doc);
        }
      }
    }
  } catch (error) {
    if (!isScrapIndexPreconditionError(error)) {
      throw error;
    }
    logger.warn("스크랩 기존 게시글 중복 조회 인덱스가 없어 건너뜁니다.", {
      code: error.code,
      message: error.message,
    });
  }
  return null;
}

/**
 * 원격 글을 fetch/parse/sanitize/중복검사까지 수행한다.
 * @param {unknown} rawUrl
 * @param {unknown} rawSourceType
 * @return {Promise<Object>}
 */
async function validateScrapPayload(rawUrl, rawSourceType) {
  let normalized = normalizeScrapUrl(rawUrl, rawSourceType);
  const fetched = await fetchScrapPage(
      normalized.accessUrl,
      normalized.sourceType,
  );
  if (fetched.finalUrl && fetched.finalUrl !== normalized.normalizedUrl) {
    normalized = normalizeScrapUrl(fetched.finalUrl, normalized.sourceType);
  }
  const accessUrl = normalized.accessUrl || normalized.normalizedUrl;
  const html = await resolveScrapHtmlForParsing(
      fetched.html,
      accessUrl,
      normalized.sourceType,
  );
  let parsed;
  if (normalized.sourceType === SCRAP_AAGAG) {
    parsed = parseAagagScrap(html, normalized.normalizedUrl);
  } else if (normalized.sourceType === SCRAP_NAVER_CAFE) {
    parsed = parseNaverCafeScrap(html, accessUrl);
    if (!parsed.contentHtml) {
      const apiParsed = await fetchNaverCafeApiScrap(accessUrl);
      if (apiParsed && apiParsed.contentHtml) {
        parsed = {
          ...apiParsed,
          title: apiParsed.title || parsed.title,
          scrapedAuthor: apiParsed.scrapedAuthor || parsed.scrapedAuthor,
          scrapedDateText: apiParsed.scrapedDateText ||
            parsed.scrapedDateText,
        };
      }
    }
  } else {
    parsed = parseNaverBlogScrap(html, normalized.normalizedUrl);
  }
  const warnings = [];
  if (!parsed.title) warnings.push("제목을 찾지 못했습니다.");
  if (!parsed.contentHtml) warnings.push("본문을 찾지 못했습니다.");
  const duplicatePost = await findDuplicateScrapPost(normalized.normalizedUrl);
  if (duplicatePost) warnings.push("이미 같은 URL로 발행된 게시글이 있습니다.");
  const mediaCounts = countScrapMedia(parsed.contentHtml);

  return {
    ok: true,
    canPublish: !duplicatePost && Boolean(parsed.title && parsed.contentHtml),
    sourceType: normalized.sourceType,
    normalizedUrl: normalized.normalizedUrl,
    title: parsed.title,
    scrapedAuthor: parsed.scrapedAuthor,
    scrapedDateText: parsed.scrapedDateText,
    contentHtml: parsed.contentHtml,
    previewHtml: buildScrapPreviewHtml(parsed, normalized.normalizedUrl),
    mediaCounts,
    warnings,
    duplicatePost,
  };
}

/**
 * Realtime Database 카테고리 목록을 읽는다.
 * @return {Promise<Array<unknown>>}
 */
async function loadScrapBoards() {
  const snapshot = await admin.database().ref("CATEGORIES").get();
  const raw = snapshot.val();
  const retired = new Set(["deal", "hotdeal", "hot_deal", "aeroroute_news",
    "secretflying_news", "workingholiday_news"]);
  return (Array.isArray(raw) ? raw : Object.values(raw || {}))
      .filter((board) => board && !retired.has(board.id));
}

/**
 * Realtime Database 카테고리를 찾아 발행 가능 여부를 확인한다.
 * @param {string} boardId
 * @return {Promise<Object>}
 */
async function requireScrapBoard(boardId) {
  const entries = await loadScrapBoards();
  for (const entry of entries) {
    if (!entry || String(entry.id || "") !== boardId) continue;
    if (boardId === "seats") {
      throw new HttpsError(
          "invalid-argument",
          "오늘의 좌석 카테고리에는 스크랩 업로드를 할 수 없습니다.",
      );
    }
    return entry;
  }
  throw new HttpsError("invalid-argument", "카테고리를 찾을 수 없습니다.");
}

/**
 * 일반 사용자 스크랩 업로드에서 허용되는 카테고리인지 확인한다.
 * @param {string} boardId
 * @return {Promise<Object>}
 */
async function requireUserScrapBoard(boardId) {
  const entry = await requireScrapBoard(boardId);
  if (
    boardId === "notice" ||
    boardId === "milecatch_guide" ||
    entry.fabEnabled !== true
  ) {
    throw new HttpsError(
        "permission-denied",
        "이 카테고리에는 스크랩 업로드를 할 수 없습니다.",
    );
  }
  return entry;
}

/**
 * 한국 시간 기준 yyyyMMdd 파티션을 만든다.
 * @return {string}
 */
function koreaDateKey() {
  return new Intl.DateTimeFormat("en-CA", {
    timeZone: "Asia/Seoul",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).format(new Date()).replace(/-/g, "");
}

/**
 * 커뮤니티 라벨 타입별 기본 필드를 만든다.
 * @param {string} type
 * @param {string} targetId
 * @return {{displayName: string, subtitle: string, linkValue: string,
 *   sourcePath: string}}
 */
function communityLabelDefaults(type, targetId) {
  switch (type) {
    case "branch":
      return {
        displayName: targetId,
        subtitle: "상품권 지점",
        linkValue: `branch:${targetId}`,
        sourcePath: `branches/${targetId}`,
      };
    case "giftcard":
      return {
        displayName: targetId,
        subtitle: "상품권 시세",
        linkValue: `giftcard-rate:${targetId}`,
        sourcePath: `giftcards/${targetId}`,
      };
    case "calculator":
      return {
        displayName: targetId,
        subtitle: "계산",
        linkValue: `calculator:${targetId}`,
        sourcePath: "",
      };
    default:
      return {
        displayName: targetId,
        subtitle: "",
        linkValue: "",
        sourcePath: "",
      };
  }
}

/**
 * 클라이언트에서 전달한 커뮤니티 라벨 한 개를 정규화한다.
 * @param {unknown} raw
 * @return {Object | null}
 */
function normalizeCommunityLabel(raw) {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) {
    return null;
  }

  const data = raw;
  const type = asIdString(data.type || data.labelType);
  if (!["branch", "giftcard", "calculator"].includes(type)) return null;
  const targetId = asIdString(data.targetId);
  const fallbackKey = type && targetId ?
    `${type}:${targetId}` :
    asIdString(data.key || data.labelId);
  const defaults = communityLabelDefaults(type, targetId);
  const label = {
    key: asIdString(data.key || data.labelId) || fallbackKey,
    type,
    targetId,
    displayName: asOptionalString(data.displayName || data.labelName) ||
      defaults.displayName,
    subtitle: asOptionalString(data.subtitle) || defaults.subtitle,
    linkValue: asOptionalString(data.linkValue || data.deepLink) ||
      defaults.linkValue,
    sourcePath: asOptionalString(data.sourcePath) || defaults.sourcePath,
  };

  if (
    !label.key ||
    !label.type ||
    !label.targetId ||
    !label.displayName ||
    !label.linkValue
  ) {
    return null;
  }

  return label;
}

/**
 * 커뮤니티 라벨 목록을 중복 제거하고 제한 개수까지 정규화한다.
 * @param {unknown} rawLabels
 * @return {Object[]}
 */
function normalizeCommunityLabels(rawLabels) {
  if (!Array.isArray(rawLabels)) {
    return [];
  }

  const seen = new Set();
  const labels = [];
  for (const raw of rawLabels) {
    const label = normalizeCommunityLabel(raw);
    if (!label || seen.has(label.key)) continue;
    seen.add(label.key);
    labels.push(label);
    if (labels.length >= SCRAP_MAX_COMMUNITY_LABELS) break;
  }
  return labels;
}

/**
 * 라벨 저장에 필요한 labels, labelKeys, entityRefs payload를 만든다.
 * @param {unknown} rawLabels
 * @return {{labels: Object[], labelKeys: string[], entityRefs: Object}}
 */
function communityLabelPayload(rawLabels) {
  const labels = normalizeCommunityLabels(rawLabels);
  const branchIds = [];
  const giftcardIds = [];
  const calculatorKinds = [];

  for (const label of labels) {
    switch (label.type) {
      case "branch":
        branchIds.push(label.targetId);
        break;
      case "giftcard":
        giftcardIds.push(label.targetId);
        break;
      case "calculator":
        calculatorKinds.push(label.targetId);
        break;
    }
  }

  const entityRefs = {};
  if (branchIds.length > 0) {
    entityRefs.branchIds = branchIds;
    entityRefs.branchId = branchIds[0];
  }
  if (giftcardIds.length > 0) {
    entityRefs.giftcardIds = giftcardIds;
    entityRefs.giftcardId = giftcardIds[0];
  }
  if (calculatorKinds.length > 0) {
    entityRefs.calculatorKinds = calculatorKinds;
  }

  return {
    labels,
    labelKeys: labels.map((label) => label.key),
    entityRefs,
  };
}

/**
 * 라벨 타입에 해당하는 labeledPosts 인덱스 ref를 반환한다.
 * @param {FirebaseFirestore.Firestore} db
 * @param {Object} label
 * @param {string} postId
 * @return {FirebaseFirestore.DocumentReference|null}
 */
function communityLabelIndexRef(db, label, postId) {
  switch (label.type) {
    case "branch":
      return db.collection("branches")
          .doc(label.targetId)
          .collection("labeledPosts")
          .doc(postId);
    case "giftcard":
      return db.collection("giftcards")
          .doc(label.targetId)
          .collection("labeledPosts")
          .doc(postId);
    default:
      return null;
  }
}

/**
 * HTML 본문에서 인덱스용 대표 이미지를 찾는다.
 * @param {string} contentHtml
 * @return {string}
 */
function firstImageUrlFromHtml(contentHtml) {
  if (!contentHtml) return "";
  const $ = cheerio.load(contentHtml);
  return safeScrapUrl($("img").first().attr("src"));
}

/**
 * HTML 본문에서 인덱스용 미리보기 텍스트를 만든다.
 * @param {string} contentHtml
 * @return {string}
 */
function previewTextFromHtml(contentHtml) {
  if (!contentHtml) return "";
  const $ = cheerio.load(contentHtml);
  return cleanScrapText($.text()).slice(0, 400);
}

/**
 * labeledPosts 인덱스 문서 데이터를 만든다.
 * @param {Object} params
 * @return {Object}
 */
function communityLabelIndexData(params) {
  const postData = params.postData || {};
  const author = postData.author || {};
  const label = params.label;
  const contentHtml = asOptionalString(postData.contentHtml) || "";
  return {
    postPath: params.postPath,
    postId: asIdString(postData.postId) || params.postId,
    dateString: params.dateString,
    boardId: asIdString(postData.boardId),
    boardName: params.boardName || asIdString(postData.boardName),
    title: asOptionalString(postData.title) || "제목 없음",
    previewText: previewTextFromHtml(contentHtml),
    imageUrl: firstImageUrlFromHtml(contentHtml),
    authorId: asIdString(author.uid || postData.authorId),
    authorDisplayName: asOptionalString(
        author.displayName || postData.authorDisplayName,
    ) || "익명",
    authorPhotoURL: asOptionalString(
        author.photoURL || postData.authorPhotoURL,
    ) || "",
    commentCount: Number(postData.commentCount || postData.commentsCount || 0),
    likesCount: Number(postData.likesCount || 0),
    labelKey: label.key,
    labelType: label.type,
    targetId: label.targetId,
    labelDisplayName: label.displayName,
    labelSubtitle: label.subtitle,
    labelLinkValue: label.linkValue,
    labelSourcePath: label.sourcePath,
    isDeleted: postData.isDeleted === true,
    isHidden: postData.isHidden === true,
    createdAt: postData.createdAt,
    updatedAt: postData.updatedAt,
  };
}

/**
 * 사용자 알림 설정 값 확인. 누락된 값은 기본 ON으로 처리한다.
 * @param {Record<string, unknown>} userData
 * @param {string} key
 * @return {boolean}
 */
function isNotificationPreferenceEnabled(userData, key) {
  const preferences = userData &&
    typeof userData.notificationPreferences === "object" &&
    userData.notificationPreferences !== null ?
      userData.notificationPreferences :
      {};
  return preferences[key] !== false;
}

/**
 * 커뮤니티 알림 type을 사용자 설정 key로 변환
 * @param {string} type
 * @return {string|null}
 */
function communityNotificationPreferenceKey(type) {
  switch (type) {
    case "post_like":
      return NOTIFICATION_PREF_KEYS.communityPostLike;
    case "post_comment":
      return NOTIFICATION_PREF_KEYS.communityPostComment;
    case "comment_reply":
      return NOTIFICATION_PREF_KEYS.communityCommentReply;
    case "comment_like":
      return NOTIFICATION_PREF_KEYS.communityCommentLike;
    default:
      return null;
  }
}

/**
 * 커뮤니티 FCM 발송 여부
 * @param {Record<string, unknown>} userData
 * @param {string} type
 * @return {boolean}
 */
function shouldSendCommunityPush(userData, type) {
  const key = communityNotificationPreferenceKey(type);
  return !key || isNotificationPreferenceEnabled(userData, key);
}

/**
 * 금액 표시
 * @param {number|null} value
 * @return {string}
 */
function formatWon(value) {
  if (!Number.isFinite(value)) {
    return "";
  }
  return `${Math.round(value).toLocaleString("ko-KR")}원`;
}

// For cost control, you can set the maximum number of containers that can be
// running at the same time. This helps mitigate the impact of unexpected
// traffic spikes by instead downgrading performance. This limit is a
// per-function limit. You can override the limit for each function using the
// `maxInstances` option in the function's options, e.g.
// `onRequest({ maxInstances: 5 }, (req, res) => { ... })`.
// NOTE: setGlobalOptions does not apply to functions using the v1 API. V1
// functions should each use functions.runWith({ maxInstances: 10 }) instead.
// In the v1 API, each function can only serve one request per container, so
// this will be the maximum concurrent request count.
setGlobalOptions({maxInstances: 10});

// Create and deploy your first functions
// https://firebase.google.com/docs/functions/get-started

/**
 * 스크랩 글을 커뮤니티 게시글로 발행한다.
 * @param {Object} params
 * @param {string} params.boardId
 * @param {string} params.authorUid
 * @param {string} params.publisherUid
 * @param {unknown} params.rawUrl
 * @param {unknown} params.rawSourceType
 * @param {string} params.titleOverride
 * @param {boolean} params.adminPublish
 * @param {unknown} params.rawLabels
 * @param {string} params.boardName
 * @return {Promise<Object>}
 */
async function publishScrapPayload(params) {
  const boardId = params.boardId;
  const authorUid = params.authorUid;
  const publisherUid = params.publisherUid;
  const rawUrl = params.rawUrl;
  const rawSourceType = params.rawSourceType;
  const titleOverride = params.titleOverride;
  const adminPublish = params.adminPublish === true;
  const labelPayload = communityLabelPayload(params.rawLabels);
  const boardName = params.boardName || boardId;

  const db = admin.firestore();
  const authorRef = db.collection("users").doc(authorUid);
  const authorDoc = await authorRef.get();
  if (!authorDoc.exists) {
    throw new HttpsError("not-found", "작성자 사용자를 찾을 수 없습니다.");
  }

  const validated = await validateScrapPayload(rawUrl, rawSourceType);
  if (!validated.canPublish) {
    throw new HttpsError(
        "failed-precondition",
        "검증을 통과한 URL만 업로드할 수 있습니다.",
        {
          warnings: validated.warnings,
          duplicatePost: validated.duplicatePost,
        },
    );
  }

  const finalTitle = (titleOverride || validated.title || "").trim();
  if (!finalTitle) {
    throw new HttpsError("invalid-argument", "제목을 입력해주세요.");
  }

  const postId = crypto.randomUUID();
  const dateString = koreaDateKey();
  const author = authorDoc.data() || {};
  const postPath = `posts/${dateString}/posts/${postId}`;
  const now = admin.firestore.FieldValue.serverTimestamp();
  const sourceUrl = validated.normalizedUrl;
  const postTitle = finalTitle.slice(0, 180);
  const parsedForHtml = {
    sourceType: validated.sourceType,
    contentHtml: validated.contentHtml,
  };
  const contentHtml = buildScrapPublishHtml(parsedForHtml, sourceUrl);
  const publisherFields = adminPublish ?
    {scrapedByAdminUid: publisherUid} :
    {scrapedByUid: publisherUid};
  let postNumber = "";
  const postRef = db.collection("posts")
      .doc(dateString)
      .collection("posts")
      .doc(postId);
  await db.runTransaction(async (transaction) => {
    const metaRef = db.collection("meta").doc("postNumber");
    const sourceRef = scrapSourceRef(sourceUrl);
    const [snap, sourceSnap] = await Promise.all([
      transaction.get(metaRef),
      transaction.get(sourceRef),
    ]);
    if (sourceSnap.exists) {
      const duplicatePost = scrapDuplicatePostFromLedger(
          sourceSnap.data() || {},
      );
      if (!duplicatePost.postPath) {
        throw new HttpsError(
            "failed-precondition",
            "이미 같은 URL로 발행된 게시글이 있습니다.",
            {duplicatePost},
        );
      }
      const duplicateSnap = await transaction.get(
          db.doc(duplicatePost.postPath),
      );
      if (duplicateSnap.exists) {
        throw new HttpsError(
            "failed-precondition",
            "이미 같은 URL로 발행된 게시글이 있습니다.",
            {duplicatePost},
        );
      }
    }

    const current = Number((snap.data() || {}).number || 0);
    const next = current + 1;
    postNumber = String(next);
    const postData = {
      postId,
      postNumber,
      boardId,
      title: postTitle,
      contentHtml,
      author: {
        uid: authorUid,
        displayName: author.displayName || "익명",
        photoURL: author.photoURL || "",
        displayGrade: author.displayGrade || "이코노미 Lv.1",
        currentSkyEffect: author.currentSkyEffect || "",
      },
      viewsCount: 0,
      likesCount: 0,
      commentCount: 0,
      reportsCount: 0,
      isDeleted: false,
      isHidden: false,
      hiddenByReport: false,
      readRestriction: {
        enabled: false,
        minRank: 0,
        label: "전체 공개",
      },
      sourceUrl,
      sourceUrlNormalized: sourceUrl,
      sourceType: validated.sourceType,
      scrapedAuthor: validated.scrapedAuthor,
      scrapedDateText: validated.scrapedDateText,
      ...publisherFields,
      createdAt: now,
      updatedAt: now,
    };
    if (labelPayload.labels.length > 0) {
      postData.labels = labelPayload.labels;
      postData.labelKeys = labelPayload.labelKeys;
      if (Object.keys(labelPayload.entityRefs).length > 0) {
        postData.entityRefs = labelPayload.entityRefs;
      }
    }

    transaction.set(metaRef, {number: next}, {merge: true});
    transaction.set(postRef, postData);
    for (const label of labelPayload.labels) {
      const labelRef = communityLabelIndexRef(db, label, postId);
      if (!labelRef) continue;
      transaction.set(
          labelRef,
          communityLabelIndexData({
            postPath,
            postId,
            dateString,
            postData,
            label,
            boardName,
          }),
          {merge: true},
      );
    }
    transaction.set(db.collection("post_numbers").doc(postNumber), {
      postNumber,
      postPath,
      dateString,
      postId,
      boardId,
      title: postTitle,
      authorUid,
      isDeleted: false,
      isHidden: false,
      createdAt: now,
      updatedAt: now,
    });
    transaction.set(authorRef.collection("my_posts").doc(postId), {
      postPath,
      postId,
      postNumber,
      dateString,
      title: postTitle,
      boardId,
      createdAt: now,
    });
    transaction.set(sourceRef, {
      sourceUrl,
      sourceUrlNormalized: sourceUrl,
      sourceType: validated.sourceType,
      postId,
      postNumber,
      dateString,
      postPath,
      boardId,
      title: postTitle,
      authorUid,
      createdAt: now,
      updatedAt: now,
    });
    transaction.update(authorRef, {
      postsCount: admin.firestore.FieldValue.increment(1),
    });
  });

  return {
    ok: true,
    postId,
    postNumber,
    dateString,
    postPath,
  };
}

/**
 * 관리자 스크랩 URL을 검증하고 미리보기 데이터를 반환한다.
 */
exports.validateScrapPost = onCall({
  region: COMMUNITY_REGION,
  timeoutSeconds: 60,
  memory: "512MiB",
}, async (request) => {
  const uid = requireAuthUid(request);
  await requireAdmin(uid);
  const data = request.data || {};
  return validateScrapPayload(data.url, data.sourceType);
});

/**
 * 일반 사용자용 네이버 블로그/카페 스크랩 URL을 검증한다.
 */
exports.validateUserScrapPost = onCall({
  region: COMMUNITY_REGION,
  timeoutSeconds: 60,
  memory: "512MiB",
}, async (request) => {
  requireAuthUid(request);
  const data = request.data || {};
  const sourceType = normalizeScrapSourceValue(data.sourceType) || SCRAP_NAVER;
  if (sourceType !== SCRAP_NAVER && sourceType !== SCRAP_NAVER_CAFE) {
    throw new HttpsError(
        "permission-denied",
        "사용자 스크랩은 네이버 블로그와 네이버 카페만 지원합니다.",
    );
  }
  return validateScrapPayload(data.url, sourceType);
});

/**
 * 관리자 스크랩 글을 선택 사용자 명의의 커뮤니티 게시글로 발행한다.
 */
exports.publishScrapPost = onCall({
  region: COMMUNITY_REGION,
  timeoutSeconds: 90,
  memory: "512MiB",
}, async (request) => {
  const adminUid = requireAuthUid(request);
  await requireAdmin(adminUid);
  const data = request.data || {};
  const boardId = asIdString(data.boardId);
  const authorUid = asIdString(data.authorUid);
  const titleOverride = asOptionalString(data.titleOverride);
  if (!boardId) {
    throw new HttpsError("invalid-argument", "카테고리를 선택해주세요.");
  }
  if (!authorUid) {
    throw new HttpsError("invalid-argument", "작성자를 선택해주세요.");
  }

  const boardEntry = await requireScrapBoard(boardId);
  return publishScrapPayload({
    boardId,
    authorUid,
    publisherUid: adminUid,
    rawUrl: data.url,
    rawSourceType: data.sourceType,
    titleOverride,
    adminPublish: true,
    rawLabels: data.labels,
    boardName: asOptionalString(boardEntry.name) ||
      asOptionalString(boardEntry.title) ||
      boardId,
  });
});

/**
 * 일반 사용자용 네이버 블로그/카페 스크랩 글을 본인 명의로 발행한다.
 */
exports.publishUserScrapPost = onCall({
  region: COMMUNITY_REGION,
  timeoutSeconds: 90,
  memory: "512MiB",
}, async (request) => {
  const uid = requireAuthUid(request);
  const data = request.data || {};
  const boardId = asIdString(data.boardId);
  const titleOverride = asOptionalString(data.titleOverride);
  if (!boardId) {
    throw new HttpsError("invalid-argument", "카테고리를 선택해주세요.");
  }
  const sourceType = normalizeScrapSourceValue(data.sourceType) || SCRAP_NAVER;
  if (sourceType !== SCRAP_NAVER && sourceType !== SCRAP_NAVER_CAFE) {
    throw new HttpsError(
        "permission-denied",
        "사용자 스크랩은 네이버 블로그와 네이버 카페만 지원합니다.",
    );
  }

  const boardEntry = await requireUserScrapBoard(boardId);
  return publishScrapPayload({
    boardId,
    authorUid: uid,
    publisherUid: uid,
    rawUrl: data.url,
    rawSourceType: sourceType,
    titleOverride,
    adminPublish: false,
    rawLabels: data.labels,
    boardName: asOptionalString(boardEntry.name) ||
      asOptionalString(boardEntry.title) ||
      boardId,
  });
});

/**
 * 게시글 좋아요 알림 Cloud Function
 * 트리거: posts/{date}/posts/{postId}/likes/{uid} onCreate
 *
 * 1번 사용자가 게시글을 생성
 * 2번 사용자가 해당 게시글을 좋아요함
 * → 1번 사용자의 디바이스에게 "2번 사용자가 게시글에 좋아요를 하였습니다." 알림 발송
 */
exports.onPostLikeCreated = onDocumentCreated({
  document: "posts/{date}/posts/{postId}/likes/{uid}",
  region: "asia-northeast3", // 서울 리전
}, async (event) => {
  try {
    const {date, postId, uid} = event.params;

    logger.info(`좋아요 알림 시작: postId=${postId}, likedBy=${uid}`);

    // 1. 게시글 정보 조회
    const postDoc = await admin.firestore()
        .doc(`posts/${date}/posts/${postId}`)
        .get();

    if (!postDoc.exists) {
      logger.error(`게시글을 찾을 수 없음: ${postId}`);
      return;
    }

    const postData = postDoc.data();
    const authorUid = postData.author.uid;
    const postTitle = postData.title;
    const boardId = postData.boardId || "free"; // 게시판 ID

    // boardId 기반으로 boardName 가져오기
    const boardName = await getBoardName(boardId);

    // 2. 자기 자신이 좋아요한 경우 알림 발송하지 않음
    if (authorUid === uid) {
      logger.info(`자기 자신이 좋아요한 경우 알림 발송하지 않음: ${uid}`);
      return;
    }

    // 3. 좋아요한 사용자 정보 조회
    const likerDoc = await admin.firestore()
        .collection("users")
        .doc(uid)
        .get();

    if (!likerDoc.exists) {
      logger.error(`좋아요한 사용자를 찾을 수 없음: ${uid}`);
      return;
    }

    const likerData = likerDoc.data();
    const likerName = likerData.displayName || "익명";

    // 4. 게시글 작성자의 FCM 토큰 조회
    const authorDoc = await admin.firestore()
        .collection("users")
        .doc(authorUid)
        .get();

    if (!authorDoc.exists) {
      logger.error(`게시글 작성자를 찾을 수 없음: ${authorUid}`);
      return;
    }

    const authorData = authorDoc.data();
    const fcmToken = authorData.fcmToken;

    // 5. 알림 데이터를 사용자의 notifications 서브컬렉션에 저장
    const notificationData = {
      type: "post_like",
      postId: postId,
      postTitle: postTitle,
      boardId: boardId,
      boardName: boardName,
      likedBy: uid,
      likedByName: likerName,
      date: date,
      path: `/community/detail/${date}/${postId}`,
      title: "좋아요 알림",
      body: `${likerName}님이 게시글에 좋아요를 하였습니다.`,
      createdAt: admin.firestore.FieldValue.serverTimestamp(),
      isRead: false,
    };

    await admin.firestore()
        .collection("users")
        .doc(authorUid)
        .collection("notifications")
        .add(notificationData);

    logger.info(`알림 데이터 저장 완료: authorUid=${authorUid}, type=post_like`);

    if (!fcmToken || !shouldSendCommunityPush(authorData, "post_like")) {
      logger.info(`좋아요 알림 FCM 발송 생략: authorUid=${authorUid}`);
      return;
    }

    // 6. FCM 메시지 발송
    const message = {
      token: fcmToken,
      data: {
        type: "post_like",
        postId: postId,
        postTitle: postTitle,
        boardId: boardId, // 게시판 ID 추가
        boardName: boardName, // 게시판 이름 추가
        likedBy: uid,
        likedByName: likerName,
        date: date,
        path: `/community/detail/${date}/${postId}`, // deeplink용 경로
        // 알림 표시용 데이터
        notificationTitle: "좋아요 알림",
        notificationBody: `${likerName}님이 게시글에 좋아요를 하였습니다.`,
        channelId: "post_like_notifications", // ✅ data로 이동
      },
      android: {
        priority: "high", // ✅ 알림 필드 없음
      },
      apns: {
        payload: {
          aps: {
            sound: "default",
          },
        },
      },
    };

    const response = await admin.messaging().send(message);
    logger.info(`좋아요 알림 발송 성공: messageId=${response}`);

    logger.info(
        `좋아요 알림 완료: postId=${postId}, author=${authorUid}, liker=${uid}`,
    );
  } catch (error) {
    logger.error(`좋아요 알림 오류: ${error.message}`, error);
  }
});

/**
 * 댓글 알림 Cloud Function
 * 트리거: posts/{date}/posts/{postId}/comments/{commentId} onCreate
 *
 * 1번 사용자가 게시글을 생성
 * 2번 사용자가 해당 게시글에 댓글을 추가함
 * → 1번 사용자의 디바이스에게 "2번 사용자가 게시글에 댓글을 달았습니다." 알림 발송
 */
exports.onCommentCreated = onDocumentCreated({
  document: "posts/{date}/posts/{postId}/comments/{commentId}",
  region: "asia-northeast3", // 서울 리전
}, async (event) => {
  try {
    const {date, postId, commentId} = event.params;
    const commentData = event.data.data();

    logger.info(
        `댓글 알림 시작: postId=${postId}, commentId=${commentId}, ` +
        `commenter=${commentData.uid}`,
    );

    // 1. 게시글 정보 조회
    const postDoc = await admin.firestore()
        .doc(`posts/${date}/posts/${postId}`)
        .get();

    if (!postDoc.exists) {
      logger.error(`게시글을 찾을 수 없음: ${postId}`);
      return;
    }

    const postData = postDoc.data();
    const authorUid = postData.author.uid;
    const postTitle = postData.title;
    const boardId = postData.boardId || "free"; // 게시판 ID

    // boardId 기반으로 boardName 가져오기
    const boardName = await getBoardName(boardId);
    const commenterUid = commentData.uid;

    // 2. 대댓글인 경우 게시글 작성자에게 알림 발송하지 않음
    if (commentData.parentCommentId) {
      logger.info(`대댓글이므로 게시글 작성자에게 댓글 알림 발송하지 않음: ${commentId}`);
      return;
    }

    // 3. 자기 자신이 댓글을 단 경우 알림 발송하지 않음
    if (authorUid === commenterUid) {
      logger.info(`자기 자신이 댓글을 단 경우 알림 발송하지 않음: ${commenterUid}`);
      return;
    }

    // 4. 댓글 작성자 정보 조회
    const commenterDoc = await admin.firestore()
        .collection("users")
        .doc(commenterUid)
        .get();

    if (!commenterDoc.exists) {
      logger.error(`댓글 작성자를 찾을 수 없음: ${commenterUid}`);
      return;
    }

    const commenterData = commenterDoc.data();
    const commenterName = commenterData.displayName || "익명";

    // 5. 게시글 작성자의 FCM 토큰 조회
    const authorDoc = await admin.firestore()
        .collection("users")
        .doc(authorUid)
        .get();

    if (!authorDoc.exists) {
      logger.error(`게시글 작성자를 찾을 수 없음: ${authorUid}`);
      return;
    }

    const authorData = authorDoc.data();
    const fcmToken = authorData.fcmToken;

    // 6. 알림 데이터를 사용자의 notifications 서브컬렉션에 저장
    const notificationData = {
      type: "post_comment",
      postId: postId,
      postTitle: postTitle,
      boardId: boardId,
      boardName: boardName,
      commentId: commentId,
      commentedBy: commenterUid,
      commentedByName: commenterName,
      date: date,
      path: `/community/detail/${date}/${postId}`,
      title: "댓글 알림",
      body: `${commenterName}님이 게시글에 댓글을 달았습니다.`,
      createdAt: admin.firestore.FieldValue.serverTimestamp(),
      isRead: false,
    };

    await admin.firestore()
        .collection("users")
        .doc(authorUid)
        .collection("notifications")
        .add(notificationData);

    logger.info(`알림 데이터 저장 완료: authorUid=${authorUid}, type=post_comment`);

    if (!fcmToken || !shouldSendCommunityPush(authorData, "post_comment")) {
      logger.info(`댓글 알림 FCM 발송 생략: authorUid=${authorUid}`);
      return;
    }

    // 7. FCM 메시지 발송
    const message = {
      token: fcmToken,
      data: {
        type: "post_comment",
        postId: postId,
        postTitle: postTitle,
        boardId: boardId, // 게시판 ID 추가
        boardName: boardName, // 게시판 이름 추가
        commentId: commentId,
        commentedBy: commenterUid,
        commentedByName: commenterName,
        date: date,
        path: `/community/detail/${date}/${postId}`, // deeplink용 경로
        // 알림 표시용 데이터
        notificationTitle: "댓글 알림",
        notificationBody: `${commenterName}님이 게시글에 댓글을 달았습니다.`,
        channelId: "post_comment_notifications", // ✅ data로 이동
      },
      android: {
        priority: "high", // ✅ 알림 필드 없음
      },
      apns: {
        payload: {
          aps: {
            sound: "default",
          },
        },
      },
    };

    const response = await admin.messaging().send(message);
    logger.info(`댓글 알림 발송 성공: messageId=${response}`);

    logger.info(
        `댓글 알림 완료: postId=${postId}, author=${authorUid}, ` +
        `commenter=${commenterUid}`,
    );
  } catch (error) {
    logger.error(`댓글 알림 오류: ${error.message}`, error);
  }
});

/**
 * 대댓글 알림 Cloud Function
 * 트리거: posts/{date}/posts/{postId}/comments/{commentId} onCreate
 * 조거: parentCommentId가 있는 경우만 (답글인 경우)
 *
 * 1번 사용자가 게시글에 댓글을 달음
 * 2번 사용자가 1번 사용자의 댓글에 대댓글을 달음
 * → 1번 사용자의 디바이스에게 "2번 사용자가 댓글에 댓글을 달았습니다." 알림 발송
 */
exports.onReplyCreated = onDocumentCreated({
  document: "posts/{date}/posts/{postId}/comments/{commentId}",
  region: "asia-northeast3", // 서울 리전
}, async (event) => {
  try {
    const {date, postId, commentId} = event.params;
    const commentData = event.data.data();

    // parentCommentId가 없는 경우 (원댓글인 경우) 처리하지 않음
    if (!commentData.parentCommentId) {
      logger.info(`원댓글이므로 대댓글 알림 처리하지 않음: ${commentId}`);
      return;
    }

    logger.info(
        `대댓글 알림 시작: postId=${postId}, commentId=${commentId}, ` +
        `replyTo=${commentData.parentCommentId}, replier=${commentData.uid}`,
    );

    const replierUid = commentData.uid;
    const parentCommentId = commentData.parentCommentId;

    // 1. 부모 댓글 정보 조회
    const parentCommentDoc = await admin.firestore()
        .doc(`posts/${date}/posts/${postId}/comments/${parentCommentId}`)
        .get();

    if (!parentCommentDoc.exists) {
      logger.error(`부모 댓글을 찾을 수 없음: ${parentCommentId}`);
      return;
    }

    const parentCommentData = parentCommentDoc.data();
    const parentCommenterUid = parentCommentData.uid;

    // 2. 자기 자신이 대댓글을 단 경우 알림 발송하지 않음
    if (parentCommenterUid === replierUid) {
      logger.info(
          `자기 자신이 대댓글을 단 경우 알림 발송하지 않음: ${replierUid}`,
      );
      return;
    }

    // 3. 대댓글 작성자 정보 조회
    const replierDoc = await admin.firestore()
        .collection("users")
        .doc(replierUid)
        .get();

    if (!replierDoc.exists) {
      logger.error(`대댓글 작성자를 찾을 수 없음: ${replierUid}`);
      return;
    }

    const replierData = replierDoc.data();
    const replierName = replierData.displayName || "익명";

    // 4. 부모 댓글 작성자의 FCM 토큰 조회
    const parentCommenterDoc = await admin.firestore()
        .collection("users")
        .doc(parentCommenterUid)
        .get();

    if (!parentCommenterDoc.exists) {
      logger.error(`부모 댓글 작성자를 찾을 수 없음: ${parentCommenterUid}`);
      return;
    }

    const parentCommenterData = parentCommenterDoc.data();
    const fcmToken = parentCommenterData.fcmToken;

    // 5. 게시글 정보 조회 (boardId, boardName용)
    const postDoc = await admin.firestore()
        .doc(`posts/${date}/posts/${postId}`)
        .get();

    let boardId = "free";
    let boardName = "자유게시판";

    if (postDoc.exists) {
      const postData = postDoc.data();
      boardId = postData.boardId || "free";

      // boardId 기반으로 boardName 매핑
      const boardNameMap = {
        "free": "자유게시판",
        "question": "마일리지",
        "deal": "적립/카드 혜택",
        "seat_share": "좌석 공유",
        "review": "항공 리뷰",
        "error_report": "오류 신고",
        "suggestion": "건의사항",
        "notice": "운영 공지사항",
      };
      boardName = boardNameMap[boardId] || "자유게시판";
    }

    // 6. 알림 데이터를 사용자의 notifications 서브컬렉션에 저장
    const notificationData = {
      type: "comment_reply",
      postId: postId,
      boardId: boardId,
      boardName: boardName,
      commentId: commentId,
      parentCommentId: parentCommentId,
      repliedBy: replierUid,
      repliedByName: replierName,
      date: date,
      path: `/community/detail/${date}/${postId}`,
      title: "대댓글 알림",
      body: `${replierName}님이 댓글에 댓글을 달았습니다.`,
      createdAt: admin.firestore.FieldValue.serverTimestamp(),
      isRead: false,
    };

    await admin.firestore()
        .collection("users")
        .doc(parentCommenterUid)
        .collection("notifications")
        .add(notificationData);

    logger.info(
        `알림 데이터 저장 완료: parentCommenterUid=${parentCommenterUid}, ` +
        `type=comment_reply`,
    );

    if (!fcmToken ||
        !shouldSendCommunityPush(parentCommenterData, "comment_reply")) {
      logger.info(`대댓글 알림 FCM 발송 생략: uid=${parentCommenterUid}`);
      return;
    }

    // 7. FCM 메시지 발송
    const message = {
      token: fcmToken,
      data: {
        type: "comment_reply",
        postId: postId,
        boardId: boardId, // 게시판 ID 추가
        boardName: boardName, // 게시판 이름 추가
        commentId: commentId,
        parentCommentId: parentCommentId,
        repliedBy: replierUid,
        repliedByName: replierName,
        date: date,
        path: `/community/detail/${date}/${postId}`, // deeplink용 경로
        // 알림 표시용 데이터
        notificationTitle: "대댓글 알림",
        notificationBody: `${replierName}님이 댓글에 댓글을 달았습니다.`,
        channelId: "comment_reply_notifications", // ✅ data로 이동
      },
      android: {
        priority: "high", // ✅ 알림 필드 없음
      },
      apns: {
        payload: {
          aps: {
            sound: "default",
          },
        },
      },
    };

    const response = await admin.messaging().send(message);
    logger.info(`대댓글 알림 발송 성공: messageId=${response}`);

    logger.info(
        `대댓글 알림 완료: postId=${postId}, parentCommenter=${parentCommenterUid}, ` +
        `replier=${replierUid}`,
    );
  } catch (error) {
    logger.error(`대댓글 알림 오류: ${error.message}`, error);
  }
});

/**
 * 댓글 좋아요 알림 Cloud Function
 * 트리거: posts/{date}/posts/{postId}/comments/{commentId}/likes/{uid} onCreate
 *
 * 1번 사용자가 게시글을 생성
 * 2번 사용자가 해당 게시글에 댓글을 추가함
 * 3번 사용자가 2번 사용자의 댓글에 좋아요를 함
 * → 2번 사용자의 디바이스에게 "3번 사용자가 댓글에 좋아요를 하였습니다." 알림 발송
 */
exports.onCommentLikeCreated = onDocumentCreated({
  document: "posts/{date}/posts/{postId}/comments/{commentId}/likes/{uid}",
  region: "asia-northeast3", // 서울 리전
}, async (event) => {
  try {
    const {date, postId, commentId, uid} = event.params;

    logger.info(
        `댓글 좋아요 알림 시작: postId=${postId}, commentId=${commentId}, ` +
        `likedBy=${uid}`,
    );

    // 1. 댓글 정보 조회
    const commentDoc = await admin.firestore()
        .doc(`posts/${date}/posts/${postId}/comments/${commentId}`)
        .get();

    if (!commentDoc.exists) {
      logger.error(`댓글을 찾을 수 없음: ${commentId}`);
      return;
    }

    const commentData = commentDoc.data();
    const commenterUid = commentData.uid;
    const commenterName = commentData.displayName || "익명";

    // 2. 자기 자신이 좋아요한 경우 알림 발송하지 않음
    if (commenterUid === uid) {
      logger.info(
          `자기 자신이 댓글에 좋아요한 경우 알림 발송하지 않음: ${uid}`,
      );
      return;
    }

    // 3. 좋아요한 사용자 정보 조회
    const likerDoc = await admin.firestore()
        .collection("users")
        .doc(uid)
        .get();

    if (!likerDoc.exists) {
      logger.error(`좋아요한 사용자를 찾을 수 없음: ${uid}`);
      return;
    }

    const likerData = likerDoc.data();
    const likerName = likerData.displayName || "익명";

    // 4. 댓글 작성자의 FCM 토큰 조회
    const commenterDoc = await admin.firestore()
        .collection("users")
        .doc(commenterUid)
        .get();

    if (!commenterDoc.exists) {
      logger.error(`댓글 작성자를 찾을 수 없음: ${commenterUid}`);
      return;
    }

    const commenterUserData = commenterDoc.data();
    const fcmToken = commenterUserData.fcmToken;

    // 5. 게시글 정보 조회 (boardId, boardName용)
    const postDoc = await admin.firestore()
        .doc(`posts/${date}/posts/${postId}`)
        .get();

    let boardId = "free";
    let boardName = "자유게시판";

    if (postDoc.exists) {
      const postData = postDoc.data();
      boardId = postData.boardId || "free";

      // boardId 기반으로 boardName 매핑
      const boardNameMap = {
        "free": "자유게시판",
        "question": "마일리지",
        "deal": "적립/카드 혜택",
        "seat_share": "좌석 공유",
        "review": "항공 리뷰",
        "error_report": "오류 신고",
        "suggestion": "건의사항",
        "notice": "운영 공지사항",
      };
      boardName = boardNameMap[boardId] || "자유게시판";
    }

    // 6. 알림 데이터를 사용자의 notifications 서브컬렉션에 저장
    const notificationData = {
      type: "comment_like",
      postId: postId,
      boardId: boardId,
      boardName: boardName,
      commentId: commentId,
      likedBy: uid,
      likedByName: likerName,
      commenterName: commenterName,
      date: date,
      path: `/community/detail/${date}/${postId}`,
      title: "댓글 좋아요 알림",
      body: `${likerName}님이 댓글에 좋아요를 하였습니다.`,
      createdAt: admin.firestore.FieldValue.serverTimestamp(),
      isRead: false,
    };

    await admin.firestore()
        .collection("users")
        .doc(commenterUid)
        .collection("notifications")
        .add(notificationData);

    logger.info(
        `알림 데이터 저장 완료: commenterUid=${commenterUid}, ` +
        `type=comment_like`,
    );

    if (!fcmToken ||
        !shouldSendCommunityPush(commenterUserData, "comment_like")) {
      logger.info(`댓글 좋아요 알림 FCM 발송 생략: uid=${commenterUid}`);
      return;
    }

    // 7. FCM 메시지 발송
    const message = {
      token: fcmToken,
      data: {
        type: "comment_like",
        postId: postId,
        boardId: boardId, // 게시판 ID 추가
        boardName: boardName, // 게시판 이름 추가
        commentId: commentId,
        likedBy: uid,
        likedByName: likerName,
        commenterName: commenterName,
        date: date,
        path: `/community/detail/${date}/${postId}`, // deeplink용 경로
        // 알림 표시용 데이터
        notificationTitle: "댓글 좋아요 알림",
        notificationBody: `${likerName}님이 댓글에 좋아요를 하였습니다.`,
        channelId: "comment_like_notifications", // ✅ data로 이동
      },
      android: {
        priority: "high", // ✅ 알림 필드 없음
      },
      apns: {
        payload: {
          aps: {
            sound: "default",
          },
        },
      },
    };

    const response = await admin.messaging().send(message);
    logger.info(`댓글 좋아요 알림 발송 성공: messageId=${response}`);

    logger.info(
        `댓글 좋아요 알림 완료: postId=${postId}, commenter=${commenterUid}, ` +
        `liker=${uid}`,
    );
  } catch (error) {
    logger.error(`댓글 좋아요 알림 오류: ${error.message}`, error);
  }
});

/**
 * 네이버 OAuth 콜백을 앱 딥링크로 전달하는 브리지
 * Naver Console Callback URL에 이 함수 URL을 등록한다.
 */
exports.naverOauthBridge = onRequest(
    {region: OAUTH_REGION},
    (request, response) => {
      const query = request.query || {};
      const hasCode = Boolean(asOptionalString(query.code));
      const hasState = Boolean(asOptionalString(query.state));
      const error = asOptionalString(query.error);
      logger.info("naverOauthBridge callback received", {
        hasCode,
        hasState,
        error: error || null,
      });

      const redirectUrl = buildNaverAppCallback(query);
      response.set("Cache-Control", "no-store");
      response.redirect(302, redirectUrl);
    },
);

/**
 * 카카오 OAuth 콜백을 앱 딥링크로 전달하는 브리지
 * Kakao Console Redirect URI에 이 함수 URL을 등록한다.
 */
exports.kakaoOauthBridge = onRequest(
    {region: OAUTH_REGION},
    (request, response) => {
      const query = request.query || {};
      const hasCode = Boolean(asOptionalString(query.code));
      const hasState = Boolean(asOptionalString(query.state));
      const error = asOptionalString(query.error);
      logger.info("kakaoOauthBridge callback received", {
        hasCode,
        hasState,
        error: error || null,
      });

      const redirectUrl = buildOauthAppCallback("kakao", query);
      response.set("Cache-Control", "no-store");
      response.redirect(302, redirectUrl);
    },
);

/**
 * 네이버 OAuth code를 Firebase Custom Token으로 교환
 */
exports.createNaverCustomToken = onCall({
  region: OAUTH_REGION,
  secrets: [NAVER_CLIENT_ID, NAVER_CLIENT_SECRET],
}, async (request) => {
  const data = request.data || {};
  const code = asOptionalString(data.code) || "";
  const state = asOptionalString(data.state) || "";
  const redirectUri = asOptionalString(data.redirectUri) || "";

  if (!code || !state || !redirectUri) {
    throw new HttpsError(
        "invalid-argument",
        "code/state/redirectUri는 필수입니다.",
    );
  }

  try {
    const tokenUrl = new URL("https://nid.naver.com/oauth2.0/token");
    tokenUrl.searchParams.set("grant_type", "authorization_code");
    tokenUrl.searchParams.set("client_id", NAVER_CLIENT_ID.value());
    tokenUrl.searchParams.set("client_secret", NAVER_CLIENT_SECRET.value());
    tokenUrl.searchParams.set("code", code);
    tokenUrl.searchParams.set("state", state);
    tokenUrl.searchParams.set("redirect_uri", redirectUri);

    const tokenResponse = await globalThis.fetch(tokenUrl, {
      method: "GET",
      headers: {
        "Accept": "application/json",
      },
    });

    const tokenPayload = await tokenResponse.json();
    const accessToken = asOptionalString(tokenPayload.access_token) || "";

    if (!tokenResponse.ok || !accessToken) {
      logger.error("Naver token exchange failed", {
        status: tokenResponse.status,
        tokenPayload,
      });
      throw new HttpsError("internal", "네이버 토큰 발급에 실패했습니다.");
    }

    const profileResponse = await globalThis.fetch(
        "https://openapi.naver.com/v1/nid/me",
        {
          method: "GET",
          headers: {
            "Authorization": `Bearer ${accessToken}`,
            "Accept": "application/json",
          },
        },
    );

    const profilePayload = await profileResponse.json();
    const profileResponseBody =
      profilePayload && typeof profilePayload === "object" ?
        profilePayload.response || {} :
        {};
    const normalizedProfile = normalizeNaverProfile(profileResponseBody);
    const providerUid = normalizedProfile.id;

    if (!profileResponse.ok || !providerUid) {
      logger.error("Naver profile lookup failed", {
        status: profileResponse.status,
        profilePayload,
      });
      throw new HttpsError("internal", "네이버 프로필 조회에 실패했습니다.");
    }

    const firebaseUid = `naver:${providerUid}`;
    const firebaseToken = await admin.auth().createCustomToken(firebaseUid, {
      provider: "naver",
      providerUid,
    });

    return {
      firebaseToken,
      provider: "naver",
      providerUid,
      providerProfile: normalizedProfile,
    };
  } catch (error) {
    if (error instanceof HttpsError) {
      throw error;
    }

    logger.error("createNaverCustomToken unexpected error", error);
    throw new HttpsError("internal", "네이버 로그인 처리 중 오류가 발생했습니다.");
  }
});

/**
 * 카카오 OAuth code를 Firebase Custom Token으로 교환
 */
exports.createKakaoCustomToken = onCall({
  region: OAUTH_REGION,
  secrets: [KAKAO_REST_API_KEY, KAKAO_CLIENT_SECRET],
}, async (request) => {
  const data = request.data || {};
  const code = asOptionalString(data.code) || "";
  const state = asOptionalString(data.state) || "";
  const redirectUri = asOptionalString(data.redirectUri) || "";

  if (!code || !state || !redirectUri) {
    throw new HttpsError(
        "invalid-argument",
        "code/state/redirectUri는 필수입니다.",
    );
  }

  try {
    const tokenBody = new URLSearchParams();
    tokenBody.set("grant_type", "authorization_code");
    tokenBody.set("client_id", KAKAO_REST_API_KEY.value());
    tokenBody.set("client_secret", KAKAO_CLIENT_SECRET.value());
    tokenBody.set("redirect_uri", redirectUri);
    tokenBody.set("code", code);

    const tokenResponse = await globalThis.fetch(
        "https://kauth.kakao.com/oauth/token",
        {
          method: "POST",
          headers: {
            "Content-Type": "application/x-www-form-urlencoded;charset=utf-8",
            "Accept": "application/json",
          },
          body: tokenBody.toString(),
        },
    );

    const tokenPayload = await tokenResponse.json();
    const accessToken = asOptionalString(tokenPayload.access_token) || "";

    if (!tokenResponse.ok || !accessToken) {
      logger.error("Kakao token exchange failed", {
        status: tokenResponse.status,
        tokenPayload,
      });
      throw new HttpsError("internal", "카카오 토큰 발급에 실패했습니다.");
    }

    const profileResponse = await globalThis.fetch(
        "https://kapi.kakao.com/v2/user/me",
        {
          method: "GET",
          headers: {
            "Authorization": `Bearer ${accessToken}`,
            "Accept": "application/json",
          },
        },
    );

    const profilePayload = await profileResponse.json();
    const normalizedProfile = normalizeKakaoProfile(profilePayload || {});
    const providerUid = normalizedProfile.id;

    if (!profileResponse.ok || !providerUid) {
      logger.error("Kakao profile lookup failed", {
        status: profileResponse.status,
        profilePayload,
      });
      throw new HttpsError("internal", "카카오 프로필 조회에 실패했습니다.");
    }

    const firebaseUid = `kakao:${providerUid}`;
    const firebaseToken = await admin.auth().createCustomToken(firebaseUid, {
      provider: "kakao",
      providerUid,
    });

    return {
      firebaseToken,
      provider: "kakao",
      providerUid,
      providerProfile: normalizedProfile,
    };
  } catch (error) {
    if (error instanceof HttpsError) {
      throw error;
    }

    logger.error("createKakaoCustomToken unexpected error", error);
    throw new HttpsError("internal", "카카오 로그인 처리 중 오류가 발생했습니다.");
  }
});

// ── 세계지도(milecatch) 스탬프 소비: 서버 권위 트랜잭션 ──────────
// 클라이언트가 스탬프 잔액/비용을 조작하지 못하도록 해제 비용을 서버가 결정하고
// users/{uid}/exploreWallet/main.passportStamps 를 트랜잭션으로 차감한다.

// ── 세계지도 이벤트 보상: 1회 멱등 지급 ──────────────────────────
// 커뮤니티 게시글 이미지 버튼 → /explore?event=ID 진입 시 호출.
// users/{uid}/eventClaims/{eventId} 로 1회만 지급(여러 번 눌러도 1회).
// 코드 기본값 + events/{eventId} 문서로 운영 중 on/off·금액 조정 가능.
const EVENT_REWARDS = {
  welcome2026: {amount: 100, enabled: true},
};

exports.claimEventReward = onCall({region: OAUTH_REGION}, async (request) => {
  const uid = requireAuthUid(request);
  const eventId = asOptionalString(request.data && request.data.eventId) || "";
  if (!/^[a-zA-Z0-9_-]{1,40}$/.test(eventId)) {
    throw new HttpsError("invalid-argument", "알 수 없는 이벤트입니다.");
  }
  const db = admin.firestore();
  const claimRef = db.doc(`users/${uid}/eventClaims/${eventId}`);
  const walletRef = db.doc(`users/${uid}/exploreWallet/main`);
  const eventRef = db.doc(`events/${eventId}`);
  return db.runTransaction(async (tx) => {
    // 트랜잭션: 읽기 → 판정 → 쓰기(원자적). 동시 호출/중복 탭도 1회만.
    const claimSnap = await tx.get(claimRef);
    const walletSnap = await tx.get(walletRef);
    const eventSnap = await tx.get(eventRef);
    const balance = Number((walletSnap.data() || {}).passportStamps || 0);

    // 이미 받았으면 멱등 종료(추가 지급 없음).
    if (claimSnap.exists) {
      return {already: true, amount: 0, passportStamps: balance};
    }

    // 코드 기본값 + Firestore events 문서(운영 토글) 병합.
    const cfg = EVENT_REWARDS[eventId] || null;
    const evt = eventSnap.exists ? (eventSnap.data() || {}) : {};
    const enabled = evt.enabled !== undefined ?
      evt.enabled === true :
      (cfg ? cfg.enabled === true : false);
    const amount = Number.isFinite(Number(evt.amount)) ?
      Number(evt.amount) :
      (cfg ? Number(cfg.amount) : 0);

    // 기간 제한(옵션): events 문서에 endAt(Timestamp)이 있으면 만료 검사.
    let expired = false;
    if (evt.endAt && typeof evt.endAt.toMillis === "function") {
      expired = Date.now() > evt.endAt.toMillis();
    }

    if (!enabled || expired || !(amount > 0)) {
      throw new HttpsError(
          "failed-precondition", "종료되었거나 존재하지 않는 이벤트입니다.");
    }

    const next = balance + amount;
    tx.set(walletRef, {passportStamps: next}, {merge: true});
    tx.set(claimRef, {
      claimedAt: admin.firestore.FieldValue.serverTimestamp(),
      amount: amount,
    }, {merge: true});
    return {already: false, amount: amount, passportStamps: next};
  });
});

// ── 쿠폰: 스탬프 지급 코드 ───────────────────────────────────────
// coupons/{CODE} = {code, stampAmount, maxRedemptions(0=무제한), redeemedCount,
//   active, memo, expiresAt?, createdBy, createdAt}
// 사용자: users/{uid}/couponRedemptions/{CODE} 로 1인 1회 멱등.
const COUPON_CODE_RE = /^[A-Z0-9_-]{3,32}$/;

/** 쿠폰 사용(스탬프 지급) — 1인 1회. 코드는 대문자 정규화. */
exports.redeemCoupon = onCall({region: OAUTH_REGION}, async (request) => {
  const uid = requireAuthUid(request);
  const code = (asOptionalString(request.data && request.data.code) || "")
      .trim().toUpperCase();
  if (!COUPON_CODE_RE.test(code)) {
    throw new HttpsError("invalid-argument", "쿠폰 코드를 확인해주세요.");
  }
  const db = admin.firestore();
  const couponRef = db.doc(`coupons/${code}`);
  const redeemRef = db.doc(`users/${uid}/couponRedemptions/${code}`);
  const walletRef = db.doc(`users/${uid}/exploreWallet/main`);
  return db.runTransaction(async (tx) => {
    const couponSnap = await tx.get(couponRef);
    const redeemSnap = await tx.get(redeemRef);
    const walletSnap = await tx.get(walletRef);

    if (!couponSnap.exists) {
      throw new HttpsError("not-found", "존재하지 않는 쿠폰이에요.");
    }
    if (redeemSnap.exists) {
      throw new HttpsError("already-exists", "이미 사용한 쿠폰이에요.");
    }
    const c = couponSnap.data() || {};
    if (c.active === false) {
      throw new HttpsError("failed-precondition", "사용 중지된 쿠폰이에요.");
    }
    const amount = Math.floor(Number(c.stampAmount || 0));
    if (!(amount > 0)) {
      throw new HttpsError("failed-precondition", "잘못된 쿠폰이에요.");
    }
    const maxRedemptions = Math.floor(Number(c.maxRedemptions || 0));
    const redeemedCount = Math.floor(Number(c.redeemedCount || 0));
    if (maxRedemptions > 0 && redeemedCount >= maxRedemptions) {
      throw new HttpsError("resource-exhausted", "쿠폰이 모두 소진됐어요.");
    }
    if (c.expiresAt && typeof c.expiresAt.toMillis === "function" &&
        Date.now() > c.expiresAt.toMillis()) {
      throw new HttpsError("failed-precondition", "만료된 쿠폰이에요.");
    }

    const balance = Number((walletSnap.data() || {}).passportStamps || 0);
    const next = balance + amount;
    tx.set(walletRef, {passportStamps: next}, {merge: true});
    tx.set(redeemRef, {
      code, amount,
      redeemedAt: admin.firestore.FieldValue.serverTimestamp(),
    }, {merge: true});
    tx.set(couponRef, {
      redeemedCount: admin.firestore.FieldValue.increment(1),
      lastRedeemedAt: admin.firestore.FieldValue.serverTimestamp(),
    }, {merge: true});
    return {ok: true, amount, passportStamps: next};
  });
});

/** 쿠폰 생성(관리자) — 코드 중복 금지. */
exports.createCoupon = onCall({region: OAUTH_REGION}, async (request) => {
  const uid = requireAuthUid(request);
  await requireAdmin(uid);
  const data = request.data || {};
  const code = (asOptionalString(data.code) || "").trim().toUpperCase();
  if (!COUPON_CODE_RE.test(code)) {
    throw new HttpsError("invalid-argument", "코드는 영문/숫자 3~32자여야 합니다.");
  }
  const stampAmount = Math.floor(Number(data.stampAmount || 0));
  if (!(stampAmount > 0) || stampAmount > 100000) {
    throw new HttpsError("invalid-argument", "스탬프 수량이 올바르지 않습니다.");
  }
  const maxRedemptions = Math.max(
      0,
      Math.floor(Number(data.maxRedemptions || 0)),
  );
  const memo = (asOptionalString(data.memo) || "").slice(0, 100);
  const db = admin.firestore();
  const ref = db.doc(`coupons/${code}`);
  const snap = await ref.get();
  if (snap.exists) {
    throw new HttpsError("already-exists", "이미 존재하는 코드입니다.");
  }
  await ref.set({
    code, stampAmount, maxRedemptions, memo,
    active: true, redeemedCount: 0,
    createdBy: uid,
    createdAt: admin.firestore.FieldValue.serverTimestamp(),
  });
  return {ok: true, code};
});

// hotels/{id} 생성 + 기여자 초기화 + 추가자 기여도/스탬프(+3).

// 풀이자 스탬프
// 출제자 스탬프
// 풀이 기여 점수

// 꿀팁 좋아요 토글 — 좋아요 전환 시 작성자에게 스탬프 +1(멱등).

// ✨신호 소멸: 호텔을 본 시각 기록.

// 1위 점수와 이 차이 이내면 "근접" 경고
// 신규기여 알림 최대 수신자

/**
 * 유저의 등록 FCM 토큰으로 알림 발송(무효 토큰 정리).
 * @param {string} uid 대상 유저
 * @param {string} title 제목
 * @param {string} body 본문
 * @param {Object} data 데이터 페이로드
 * @param {Object} [options] 추가 옵션({androidChannelId} 등)
 * @return {Promise<void>}
 */
async function sendPushToUser(uid, title, body, data, options = {}) {
  try {
    const db = admin.firestore();
    const tokenSet = new Set();
    // 1) 기존 단일 토큰 필드(notification_service 가 users/{uid}.fcmToken 저장)
    const userSnap = await db.doc(`users/${uid}`).get();
    const ft = userSnap.exists ? (userSnap.data() || {}).fcmToken : null;
    if (typeof ft === "string" && ft) tokenSet.add(ft);
    // 2) 멀티 토큰 서브컬렉션(registerPushToken)
    const snap = await db.collection(`users/${uid}/fcmTokens`).get();
    snap.docs.forEach((doc) => {
      if (doc.id) tokenSet.add(doc.id);
    });
    const tokens = [...tokenSet];
    if (tokens.length === 0) return;
    const payload = {};
    Object.keys(data || {}).forEach((k) => {
      payload[k] = String((data || {})[k]);
    });
    const message = {
      tokens,
      notification: {title, body},
      data: payload,
    };
    // 백그라운드 수신 시 OS 채널별 on/off 가 동작하도록 안드로이드 채널 지정
    if (options.androidChannelId) {
      message.android = {
        notification: {channelId: options.androidChannelId},
      };
    }
    const res = await admin.messaging().sendEachForMulticast(message);
    res.responses.forEach((r, i) => {
      const code = r.error && r.error.code;
      if (!r.success &&
          code === "messaging/registration-token-not-registered") {
        db.doc(`users/${uid}/fcmTokens/${tokens[i]}`).delete()
            .catch(() => {});
      }
    });
  } catch (e) {
    logger.warn("push 발송 실패", e);
  }
}

// FCM 토큰 등록(앱에서 호출).
exports.registerPushToken = onCall({region: OAUTH_REGION}, async (request) => {
  const uid = requireAuthUid(request);
  const token = asOptionalString((request.data || {}).token) || "";
  if (!token) {
    throw new HttpsError("invalid-argument", "token이 필요합니다.");
  }
  const platform = asOptionalString((request.data || {}).platform) || "";
  await admin.firestore().doc(`users/${uid}/fcmTokens/${token}`).set({
    platform,
    updatedAt: admin.firestore.FieldValue.serverTimestamp(),
  }, {merge: true});
  return {ok: true};
});

// 캐시는 함수 인스턴스 메모리(아래 변수)에만 — Firestore/호스팅 사용 안 함.
// 10분
// bbox 한 변 최대 12도(면적 제한)
// 응답 항공기 수 상한
// key → { data, fetchedAt }

/**
 * 테스트용 함수 (배포 후 확인용)
 */
exports.helloWorld = onRequest((request, response) => {
  logger.info("Hello logs!", {structuredData: true});
  response.send("Hello from Firebase Functions!");
});

// ===== 탐험 랭킹 — 집계 카운터 (Step 1: 증분 트리거 + 1회 백필) =====
// 평소 유저 동작마다 users/{uid}.lb.*(전체) / lbW.*(이번 주) 를 유지한다.

// quizSolved) 모두를 안정적으로 집계하려고 Firestore 트리거로 구현했다.
// 일일 집계(Step 2)는 이 카운터를 orderBy+limit 로 상위 N만 읽어 캐시한다.

/**
 * KST 기준 ISO 주차 키(예: "2026-W25"). 주간 랭킹 리셋 기준.
 * @return {string} 주차 키
 */
function currentWeekKeyKst() {
  const kst = new Date(Date.now() + 9 * 3600 * 1000);
  const d = new Date(Date.UTC(
      kst.getUTCFullYear(), kst.getUTCMonth(), kst.getUTCDate()));
  const dayNum = (d.getUTCDay() + 6) % 7;
  d.setUTCDate(d.getUTCDate() - dayNum + 3);
  const firstThursday = new Date(Date.UTC(d.getUTCFullYear(), 0, 4));
  const week = 1 + Math.round(
      ((d.getTime() - firstThursday.getTime()) / 86400000 -
        3 + ((firstThursday.getUTCDay() + 6) % 7)) / 7);
  return `${d.getUTCFullYear()}-W${String(week).padStart(2, "0")}`;
}

// 국가 해제 → country +1

// 도시 해제 → city +1

// 호텔·퀴즈 랭킹은 "기여(contribution)" 기반.
// hotels/{id}/contributors/{uid}.breakdown 에 등록(added)/퀴즈출제(quizCreated)/
// 꿀팁(tipCreated)/정답풀이(quizSolved) 가 누적된다(모든 기여 함수가 여기에 씀).
//   hotel = added + quizCreated + tipCreated   (등록+출제+꿀팁 합산)
//   quiz  = quizCreated + quizSolved           (출제+정답)
// 한 트리거에서 breakdown 변동분으로 둘 다 실시간 집계.

// 여권 스탬프 누적 획득 → 잔액 증가분만 stampLifetime 누적(소비는 무시)

// 미니퍼즐 진행 → game += 깬 판 수(currentLevelNumber 증가분)
// currentLevelNumber = 다음 플레이할 판(1-based) → 클리어 수 = level - 1.

// ── 1회 백필: 기존 유저의 lb.* 카운터를 현재 데이터로 채운다 ─────────
// 관리자만 호출. 대량이면 startAfter로 페이지를 나눠 여러 번 호출한다.
// 반환의 nextStartAfter 가 null 이 될 때까지 반복 호출하면 된다.

// ===== 탐험 랭킹 — Step 2: 스케줄 집계 → leaderboards 캐시 문서 =====
// 카운터(lb.* / lbW.*)를 orderBy+limit 로 상위 N명만 읽어
// leaderboards/{category}_{scope} 문서 1개에 박아둔다(클라는 이것만 읽음).
const {onSchedule} = require("firebase-functions/v2/scheduler");

// 화면 카테고리 ↔ 카운터 필드 매핑.

// 매일 06:00~22:00 KST, 2시간 간격(6/8/.../22시 = 하루 9회) 랭킹 캐시 재생성.

// 수동 재생성(관리자) — 백필/인덱스 직후 즉시 만들거나 검수할 때.

// ── 상품권 푸시(P1~P4): hasGift 세그먼트 ───────────────────────
// P1 시세 급변동 속보 / P2 30일 최고가 / P3 상테크 수익률 / P4 주간 브리핑.
// 대상: users.hasGift == true + 알림 설정(notificationPreferences) ON 유저.

const GIFTCARD_PUSH_REGION = "asia-northeast3";
// 운영 중지: false인 동안 hasGift 대상 상품권 푸시(P1~P4)는
// FCM 발송, 인앱 알림 기록, 쿨다운/브리핑 갱신을 모두 건너뛴다.
const GIFTCARD_PUSH_ENABLED = false;
const GIFTCARD_FACE_VALUE = 100000; // 시세 기준 액면가(10만원권)
const GIFTCARD_SURGE_THRESHOLD_PCT = 0.5; // P1 급변동 임계값(%)
const GIFTCARD_HISTORY_KEEP_DAYS = 45; // 시세 히스토리 보존 일수
const GIFTCARD_HIGH30D_COOLDOWN_DAYS = 7; // P2 종목별 재발송 쿨다운
const GIFTCARD_SANGTECH_COOLDOWN_DAYS = 7; // P3 유저별 재발송 쿨다운
const GIFTCARD_MILE_VALUE_KRW = 15; // P3 상테크 계산용 1마일 가치(원)
const GIFTCARD_PUSH_FANOUT_CHUNK = 20; // 세그먼트 발송 동시 처리 수

// Flutter NotificationPreferenceService 키와 1:1 대응.
const GIFTCARD_PUSH_PREF_KEYS = {
  giftcard_price_surge: "giftcard_price_surge",
  giftcard_high_30d: "giftcard_high_30d",
  giftcard_sangtech: "giftcard_sangtech",
  giftcard_weekly_brief: "giftcard_weekly_brief",
};

// type → Android 알림 채널 ID(Flutter NotificationService 채널과 동일).
const GIFTCARD_PUSH_CHANNELS = {
  giftcard_price_surge: "giftcard_price_surge_notifications",
  giftcard_high_30d: "giftcard_high_30d_notifications",
  giftcard_sangtech: "giftcard_sangtech_notifications",
  giftcard_weekly_brief: "giftcard_weekly_brief_notifications",
};

/**
 * KST 기준 날짜 키(YYYY-MM-DD).
 * @param {Date} [d] 기준 시각(기본 now)
 * @return {string}
 */
function kstDateKey(d = new Date()) {
  return new Date(d.getTime() + 9 * 3600 * 1000).toISOString().slice(0, 10);
}

/**
 * bestSellPrice(10만원권 매입가) → 매입률(%).
 * @param {number} price
 * @return {number}
 */
function giftcardSellRatePct(price) {
  return (price / GIFTCARD_FACE_VALUE) * 100;
}

/**
 * hasGift 세그먼트 중 해당 알림 설정이 켜진 유저 uid 목록.
 * @param {string} prefKey notificationPreferences 키
 * @return {Promise<string[]>}
 */
async function listGiftcardPushTargets(prefKey) {
  const db = admin.firestore();
  const snap = await db.collection("users")
      .where("hasGift", "==", true).get();
  const uids = [];
  snap.forEach((doc) => {
    const data = doc.data() || {};
    if (isNotificationPreferenceEnabled(data, prefKey)) {
      uids.push(doc.id);
    }
  });
  return uids;
}

/**
 * 상품권 인앱 알림함 기록(users/{uid}/notifications).
 * @param {string} uid
 * @param {string} type
 * @param {string} giftcardId
 * @param {string} title
 * @param {string} body
 * @return {Promise<void>}
 */
async function writeGiftcardNotif(uid, type, giftcardId, title, body) {
  try {
    const now = admin.firestore.FieldValue.serverTimestamp();
    await admin.firestore()
        .collection(`users/${uid}/notifications`)
        .add({
          type, giftcardId, title, body,
          message: body,
          read: false,
          isRead: false,
          createdAt: now,
        });
  } catch (e) {
    logger.warn("상품권 인앱 알림 기록 실패", e);
  }
}

/**
 * hasGift 세그먼트에 청크 단위로 푸시 발송 + 알림함 기록.
 * @param {string} type 알림 타입(= pref/채널 키의 근원)
 * @param {string} title 제목
 * @param {string} body 본문
 * @param {Object} data 딥링크 payload(type/channelId 는 자동 주입)
 * @return {Promise<number>} 발송 대상 수
 */
async function sendGiftcardPushToSegment(type, title, body, data) {
  if (!GIFTCARD_PUSH_ENABLED) return 0;

  const prefKey = GIFTCARD_PUSH_PREF_KEYS[type];
  const channelId = GIFTCARD_PUSH_CHANNELS[type];
  const uids = await listGiftcardPushTargets(prefKey);
  const payload = {
    ...data,
    type,
    channelId,
    notificationTitle: title,
    notificationBody: body,
  };
  for (let i = 0; i < uids.length; i += GIFTCARD_PUSH_FANOUT_CHUNK) {
    const chunk = uids.slice(i, i + GIFTCARD_PUSH_FANOUT_CHUNK);
    await Promise.all(chunk.map(async (uid) => {
      await sendPushToUser(uid, title, body, payload,
          {androidChannelId: channelId});
      await writeGiftcardNotif(
          uid, type, String(data.giftcardId || ""), title, body);
    }));
  }
  return uids.length;
}

/**
 * P1: 시세 급변동 속보.
 * giftcards/{id}.bestSellPrice 가 직전값 대비 임계값 이상 변동하면
 * hasGift 세그먼트에 즉시 발송. 종목당 KST 하루 1회 제한.
 */
exports.onGiftcardPriceSurgePush = onDocumentWritten({
  document: "giftcards/{giftcardId}",
  region: GIFTCARD_PUSH_REGION,
}, async (event) => {
  if (!GIFTCARD_PUSH_ENABLED) return;

  try {
    const {giftcardId} = event.params;
    const after = event.data.after;
    if (!after.exists || !event.data.before.exists) return;

    const beforeData = event.data.before.data() || {};
    const afterData = after.data() || {};
    const prev = asOptionalNumber(beforeData.bestSellPrice);
    const curr = asOptionalNumber(afterData.bestSellPrice);
    if (!prev || !curr || prev <= 0 || curr <= 0 || prev === curr) return;

    const changePct = ((curr - prev) / prev) * 100;
    if (Math.abs(changePct) < GIFTCARD_SURGE_THRESHOLD_PCT) return;

    // 종목당 KST 하루 1회 제한(자기 자신 재트리거는 가격 동일로 걸러짐).
    const today = kstDateKey();
    if (afterData.surgeNotifiedDate === today) return;
    await after.ref.set({surgeNotifiedDate: today}, {merge: true});

    const name = asOptionalString(afterData.name) || giftcardId;
    const branch = asOptionalString(afterData.bestSellBranchName) || "";
    const rising = changePct > 0;
    const title = rising ? `📈 ${name} 매입가 급등` : `📉 ${name} 매입가 급락`;
    const sign = rising ? "+" : "";
    const body = `${formatWon(curr)} (${sign}${changePct.toFixed(2)}%)` +
      (branch ? ` · ${branch}` : "");

    const sent = await sendGiftcardPushToSegment(
        "giftcard_price_surge", title, body, {
          giftcardId,
          giftcardName: name,
          highlight: "surge",
        });
    logger.info(`상품권 급변동 푸시: ${giftcardId} ${changePct.toFixed(2)}% ` +
      `→ ${sent}명`);
  } catch (error) {
    logger.error(`상품권 급변동 푸시 오류: ${error.message}`, error);
  }
});

/**
 * 종목별 일별 시세 스냅샷 갱신 + 오래된 항목 정리.
 * giftcardRateHistory/{giftcardId} = { days: {"YYYY-MM-DD": price} }
 * @param {string} giftcardId
 * @param {number} price 오늘 bestSellPrice
 * @return {Promise<Object>} 갱신 후 days 맵
 */
async function upsertGiftcardDailyHistory(giftcardId, price) {
  const db = admin.firestore();
  const ref = db.doc(`giftcardRateHistory/${giftcardId}`);
  const snap = await ref.get();
  const days = snap.exists ? {...(snap.data() || {}).days} : {};
  const today = kstDateKey();
  days[today] = price;
  const cutoff = kstDateKey(
      new Date(Date.now() - GIFTCARD_HISTORY_KEEP_DAYS * 86400000));
  Object.keys(days).forEach((key) => {
    if (key < cutoff) delete days[key];
  });
  await ref.set({
    days,
    updatedAt: admin.firestore.FieldValue.serverTimestamp(),
  });
  return days;
}

/**
 * P2: 30일 최고가 알림. 매일 10:30 KST.
 * 오늘 bestSellPrice 가 직전 30일 최고가를 넘으면 발송(종목별 7일 쿨다운,
 * 하루 최대 2종목 — 상승률 큰 순).
 */
exports.giftcardHigh30dPush = onSchedule({
  schedule: "30 10 * * *",
  timeZone: "Asia/Seoul",
  region: GIFTCARD_PUSH_REGION,
}, async () => {
  if (!GIFTCARD_PUSH_ENABLED) return;

  const db = admin.firestore();
  const snap = await db.collection("giftcards").get();
  const today = kstDateKey();
  const candidates = [];

  for (const doc of snap.docs) {
    const data = doc.data() || {};
    const price = asOptionalNumber(data.bestSellPrice);
    if (!price || price <= 0) continue;

    const days = await upsertGiftcardDailyHistory(doc.id, price);
    const prevPrices = Object.entries(days)
        .filter(([date]) => date !== today)
        .map(([, value]) => Number(value) || 0);
    if (prevPrices.length < 7) continue; // 히스토리 축적 전에는 미발송

    const prevMax = Math.max(...prevPrices);
    if (price <= prevMax) continue;

    const notifiedAt = data.high30dNotifiedAt &&
      typeof data.high30dNotifiedAt.toDate === "function" ?
        data.high30dNotifiedAt.toDate() : null;
    if (notifiedAt && (Date.now() - notifiedAt.getTime()) <
        GIFTCARD_HIGH30D_COOLDOWN_DAYS * 86400000) {
      continue;
    }

    candidates.push({
      giftcardId: doc.id,
      ref: doc.ref,
      name: asOptionalString(data.name) || doc.id,
      branch: asOptionalString(data.bestSellBranchName) || "",
      price,
      gainPct: ((price - prevMax) / prevMax) * 100,
    });
  }

  candidates.sort((a, b) => b.gainPct - a.gainPct);
  for (const item of candidates.slice(0, 2)) {
    const title = `💰 ${item.name} 30일 최고가`;
    const body = `매입가 ${formatWon(item.price)} — 갖고 있다면 지금이 기회` +
      (item.branch ? ` · ${item.branch}` : "");
    const sent = await sendGiftcardPushToSegment(
        "giftcard_high_30d", title, body, {
          giftcardId: item.giftcardId,
          giftcardName: item.name,
          highlight: "high30d",
        });
    await item.ref.set({
      high30dNotifiedAt: admin.firestore.FieldValue.serverTimestamp(),
    }, {merge: true});
    logger.info(`상품권 30일 최고가 푸시: ${item.giftcardId} → ${sent}명`);
  }
});

/**
 * Convert the giftcard settlement reward rate to percent.
 * @param {Object} card Settlement settings.
 * @return {number} Reward percentage.
 */
function giftcardCardRewardRatePct(card) {
  const rewardType = asOptionalString(card.rewardType);
  if (rewardType === "point") {
    const rate = asOptionalNumber(card.pointRatePercent);
    return rate && rate > 0 ? rate : null;
  }
  if (rewardType === "mile") {
    const perMile = asOptionalNumber(card.creditPerMileKRW) ||
      asOptionalNumber(card.checkPerMileKRW);
    if (perMile && perMile > 0) {
      return (GIFTCARD_MILE_VALUE_KRW / perMile) * 100;
    }
  }
  return null;
}

exports.giftcardSangtechPush = onSchedule({
  schedule: "0 11 * * 1,4",
  timeZone: "Asia/Seoul",
  region: GIFTCARD_PUSH_REGION,
}, async () => {
  if (!GIFTCARD_PUSH_ENABLED) return;

  const db = admin.firestore();

  // 1) 스프레드가 가장 낮은(매입률 최고) 종목 찾기
  const giftSnap = await db.collection("giftcards").get();
  let best = null;
  giftSnap.forEach((doc) => {
    const data = doc.data() || {};
    const price = asOptionalNumber(data.bestSellPrice);
    if (!price || price <= 0) return;
    const spreadPct = 100 - giftcardSellRatePct(price);
    if (!best || spreadPct < best.spreadPct) {
      best = {
        giftcardId: doc.id,
        name: asOptionalString(data.name) || doc.id,
        price,
        spreadPct,
      };
    }
  });
  if (!best) return;

  const userSnap = await db.collection("users")
      .where("hasGift", "==", true).get();
  const targets = userSnap.docs.filter((doc) =>
    isNotificationPreferenceEnabled(doc.data() || {},
        GIFTCARD_PUSH_PREF_KEYS.giftcard_sangtech));

  let sent = 0;
  for (let i = 0; i < targets.length; i += GIFTCARD_PUSH_FANOUT_CHUNK) {
    const chunk = targets.slice(i, i + GIFTCARD_PUSH_FANOUT_CHUNK);
    await Promise.all(chunk.map(async (userDoc) => {
      const userData = userDoc.data() || {};
      const notifiedAt = userData.giftcardSangtechNotifiedAt &&
        typeof userData.giftcardSangtechNotifiedAt.toDate === "function" ?
          userData.giftcardSangtechNotifiedAt.toDate() : null;
      if (notifiedAt && (Date.now() - notifiedAt.getTime()) <
          GIFTCARD_SANGTECH_COOLDOWN_DAYS * 86400000) {
        return;
      }

      const cardsSnap = await userDoc.ref.collection("cards")
          .limit(10).get();
      let bestCard = null;
      cardsSnap.forEach((cardDoc) => {
        const card = cardDoc.data() || {};
        const rate = giftcardCardRewardRatePct(card);
        if (rate === null) return;
        if (!bestCard || rate > bestCard.rate) {
          bestCard = {
            name: asOptionalString(card.name) || "내 카드",
            rate,
          };
        }
      });
      if (!bestCard) return;

      const netPct = bestCard.rate - best.spreadPct;
      if (netPct <= 0) return;

      const title = "💳 상테크 타이밍";
      const body = `${bestCard.name} × ${best.name} 조합, 지금 실질 수익 ` +
        `+${netPct.toFixed(2)}% (적립 ${bestCard.rate.toFixed(2)}% − ` +
        `스프레드 ${best.spreadPct.toFixed(2)}%)`;
      const payload = {
        giftcardId: best.giftcardId,
        giftcardName: best.name,
        highlight: "sangtech",
        type: "giftcard_sangtech",
        channelId: GIFTCARD_PUSH_CHANNELS.giftcard_sangtech,
        notificationTitle: title,
        notificationBody: body,
      };
      await sendPushToUser(userDoc.id, title, body, payload, {
        androidChannelId: GIFTCARD_PUSH_CHANNELS.giftcard_sangtech,
      });
      await writeGiftcardNotif(
          userDoc.id, "giftcard_sangtech", best.giftcardId, title, body);
      await userDoc.ref.set({
        giftcardSangtechNotifiedAt:
          admin.firestore.FieldValue.serverTimestamp(),
      }, {merge: true});
      sent += 1;
    }));
  }
  logger.info(`상테크 푸시: ${best.giftcardId} 기준 → ${sent}명`);
});

/**
 * P4: 주간 시세 브리핑. 금요일 10:00 KST.
 * giftcardRateHistory 로 주간 변동을 집계해 giftcardWeeklyBriefs/{weekKey}
 * 문서를 만들고, 최대 변동 종목을 카피로 세그먼트 발송.
 */
exports.giftcardWeeklyBriefPush = onSchedule({
  schedule: "0 10 * * 5",
  timeZone: "Asia/Seoul",
  region: GIFTCARD_PUSH_REGION,
}, async () => {
  if (!GIFTCARD_PUSH_ENABLED) return;

  const db = admin.firestore();
  const giftSnap = await db.collection("giftcards").get();
  const today = kstDateKey();
  const weekAgo = kstDateKey(new Date(Date.now() - 7 * 86400000));
  const items = [];

  for (const doc of giftSnap.docs) {
    const data = doc.data() || {};
    const price = asOptionalNumber(data.bestSellPrice);
    if (!price || price <= 0) continue;

    const days = await upsertGiftcardDailyHistory(doc.id, price);
    // 7일 전(없으면 그 이전 가장 가까운 날) 가격
    const pastDates = Object.keys(days)
        .filter((date) => date <= weekAgo && date !== today)
        .sort()
        .reverse();
    const prevPrice = pastDates.length > 0 ?
      Number(days[pastDates[0]]) || null : null;
    const changePct = prevPrice && prevPrice > 0 ?
      ((price - prevPrice) / prevPrice) * 100 : null;

    items.push({
      giftcardId: doc.id,
      name: asOptionalString(data.name) || doc.id,
      price,
      prevPrice,
      changePct,
      sellRatePct: giftcardSellRatePct(price),
      bestSellBranchName: asOptionalString(data.bestSellBranchName) || "",
    });
  }
  if (items.length === 0) return;

  items.sort((a, b) =>
    Math.abs(b.changePct || 0) - Math.abs(a.changePct || 0));

  const weekKey = currentWeekKeyKst();
  await db.doc(`giftcardWeeklyBriefs/${weekKey}`).set({
    weekKey,
    items,
    generatedAt: admin.firestore.FieldValue.serverTimestamp(),
  });

  const top = items.find((item) => item.changePct !== null);
  const title = "🧾 주간 상품권 시세 브리핑";
  const body = top ?
    `이번 주 ${top.name} ${top.changePct >= 0 ? "+" : ""}` +
      `${top.changePct.toFixed(2)}% — 주간 변동 한눈에 보기` :
    "이번 주 상품권 시세 요약이 도착했어요";
  const sent = await sendGiftcardPushToSegment(
      "giftcard_weekly_brief", title, body, {
        giftcardId: top ? top.giftcardId : "",
        giftcardName: top ? top.name : "",
        weekKey,
      });
  logger.info(`주간 브리핑 푸시: ${weekKey} → ${sent}명`);
});

// Session for the signed-in travel film WebView.
exports.createWebViewCustomToken = onCall({
  region: OAUTH_REGION,
  timeoutSeconds: 30,
  memory: "256MiB",
}, async (request) => {
  const uid = requireAuthUid(request);
  try {
    const token = await admin.auth().createCustomToken(uid, {
      source: "world_map_webview",
    });
    return {token};
  } catch (error) {
    if (error instanceof HttpsError) {
      throw error;
    }
    logger.error("createWebViewCustomToken unexpected error", error);
    throw new HttpsError("internal", "토큰 발급 중 오류가 발생했습니다.");
  }
});

Object.assign(exports, require("./travel"));
