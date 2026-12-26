(() => {
  const TOOL = location.hostname.endsWith("claude.ai") ? "claude" : "chatgpt";
  let isGenerating = false;
  let lastLimitHash = "";
  let lastHeartbeatAt = 0;

  function sendEvent(state, message = null) {
    try {
      chrome.runtime.sendMessage({
        type: "CHIIKAWA_EVENT",
        tool: TOOL,
        state,
        message
      });
    } catch (_e) {
      // Extension context may be invalidated on reload; ignore silently.
    }
  }

  function hasStopButton() {
    if (document.querySelector('button[data-testid="stop-button"]')) return true;
    const buttons = document.querySelectorAll("button[aria-label]");
    for (const btn of buttons) {
      const label = (btn.getAttribute("aria-label") || "").trim().toLowerCase();
      if (
        label === "stop" ||
        label === "중지" ||
        (TOOL === "claude" && (label === "interrupt" || label === "중단" || label.includes("응답 중단"))) ||
        label.includes("stop generating") ||
        label.includes("stop streaming") ||
        label.includes("stop response") ||
        label.includes("생성 중지") ||
        label.includes("스트리밍 중지") ||
        label.includes("응답 중지") ||
        label.includes("생성 취소") ||
        label.includes("이미지 생성 중지")
      ) {
        return true;
      }
    }
    if (TOOL === "claude") {
      // Session list entries are named "<title>, Claude is working" while a session runs.
      return !!document.querySelector('[aria-label$=", Claude is working"], [aria-label$=", Claude가 작업 중입니다"]');
    }
    const statusNodes = document.querySelectorAll('[role="status"], [data-testid*="image"], [class*="shimmer"], [class*="progress"]');
    const progressPatterns = [
      "creating image",
      "generating image",
      "getting started",
      "이미지 생성 중",
      "이미지를 생성하는 중",
      "이미지를 만드는 중"
    ];
    for (const node of statusNodes) {
      const text = (node.textContent || "").trim();
      if (!text || text.length > 48) continue;
      const lower = text.toLowerCase();
      if (progressPatterns.some((p) => lower === p || lower.startsWith(p))) {
        return true;
      }
    }
    return false;
  }

  function detectLimitBanner() {
    const candidates = document.querySelectorAll(
      '[role="alert"], [data-testid*="limit"], .text-token-text-error, [class*="warning"], [class*="limit"]'
    );
    const patterns = [
      "usage limit",
      "reached your",
      "too many requests",
      "rate limit",
      "limit resets",
      "한도에 도달",
      "사용량 한도",
      "요청이 너무 많"
    ];
    for (const el of candidates) {
      const text = (el.textContent || "").trim();
      if (!text || text.length > 300) continue;
      const lower = text.toLowerCase();
      if (patterns.some((p) => lower.includes(p))) {
        return text;
      }
    }
    return null;
  }

  function pollState() {
    const generatingNow = hasStopButton();
    const limitText = detectLimitBanner();

    if (limitText && limitText !== lastLimitHash) {
      lastLimitHash = limitText;
      isGenerating = false;
      sendEvent("limit", "사용량 한도에 도달했어..! 🪫");
      return;
    }

    if (generatingNow) {
      const now = Date.now();
      if (!isGenerating || now - lastHeartbeatAt > 30000) {
        isGenerating = true;
        lastHeartbeatAt = now;
        sendEvent("working");
      }
    } else if (isGenerating) {
      isGenerating = false;
      sendEvent("complete");
    }
  }

  // Notify ChiikawaDesktop that the tab is connected (auto-mutes songs by default)
  sendEvent("connect");

  const observer = new MutationObserver(() => pollState());
  observer.observe(document.body, { childList: true, subtree: true, attributes: true });
  setInterval(pollState, 1000);
})();
