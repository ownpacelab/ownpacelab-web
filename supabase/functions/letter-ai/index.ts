// AI editor for review letters: takes the coach's draft and memo and returns a revised
// draft in the house template. The coach reviews it in the editor; nothing is saved here.
// Deploy as Edge Function "letter-ai" (Supabase dashboard → Edge Functions → Deploy new → Via editor).
// Secret: ANTHROPIC_API_KEY (Edge Functions → Secrets). Never put it in the website code or chat.
// SUPABASE_URL and SUPABASE_ANON_KEY are provided by Supabase.
// Letter text is a paid asset: it is read from the database at run time and never stored in this file.
import { createClient } from "npm:@supabase/supabase-js@2.89.0";
import Anthropic from "npm:@anthropic-ai/sdk@1.14.0";
import { betaZodOutputFormat } from "npm:@anthropic-ai/sdk@1.14.0/helpers/beta/zod";
import { z } from "npm:zod@4.6.7";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const reply = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

const Draft = z.object({
  title: z.string(),
  subtitle: z.string(),
  body_md: z.string(),
  drills: z.array(z.object({ name: z.string(), text: z.string() })),
  editor_note: z.string(),
});

const RULES = `당신은 복싱 스튜디오 오운랩의 복습 레터 편집장이에요. 코치가 쓴 초안과 수업 메모를 받아, 아래 규칙에 맞는 최종안을 만들어요.

문체
- 모든 문장은 "~어요/~해요" 체. 따뜻하고 담백하게, 과장 없이.
- 가운데 점(·)을 쓰지 않아요. 나열은 쉼표나 문장으로.
- 회원 이름이나 알아볼 수 있는 개인 정보는 절대 쓰지 않아요. 메모에 있어도 지워요.
- 이모지, 느낌표 남발, "~입니다" 체, 광고 문구를 쓰지 않아요.

구조 (body_md, 순서대로)
1. 첫 문단: 소제목 없이 시작하는 공개 미리보기 문단. 이 레터의 핵심을 2~3문장으로. 잠긴 사람에게도 보이는 유일한 문단이라 읽고 싶게 써요.
2. "## " 소제목 1: 이번 수업(또는 주제)의 출발점.
3. "## 수업에서 있었던 일": 코치 메모를 바탕으로 실제 장면 한두 가지. 메모가 비어 있으면 이 섹션을 빼고 editor_note에 메모가 필요하다고 적어요. 메모에 없는 장면을 지어내지 않아요.
4. "## " 소제목: 원리 설명 (왜 그렇게 하는지).
5. "## " 소제목: 혼자 확인하는 법. "- **질문?** 설명" 형식의 체크 3개.
6. "## " 소제목: 마무리. 마지막 줄은 "오늘은 ... **한 가지**만 기억해보세요." 같은 한 가지 당부.
7. drills: 3분 라운드 연습 3개. name은 짧은 동작 이름, text는 방법과 "잘했다면 ..." 확인 기준.

분량과 형식
- 기본기: 본문 1,500~2,000자. 준코너: 1,800~2,500자, 코치 1인칭 경험과 프로 선수 한 명의 예시를 넣어도 좋아요.
- 마크다운은 "## " 소제목, "- " 목록, **굵게**, [링크 글](https://...)만 써요. 이미지 문법과 영상 링크는 코치가 넣은 것만 그대로 두고 새로 만들지 않아요.
- 기술 내용은 초안과 메모에 있는 것만 다듬어요. 새로운 기술 주장이나 수치를 지어내지 않아요.
- editor_note: 코치에게 남기는 짧은 메모 (바꾼 점, 확인이 필요한 점). 2~3문장.`;

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (request.method !== "POST") return reply(405, { error: "method" });

  let input: { slug?: string; memo?: string; draft?: Record<string, unknown> };
  try { input = await request.json(); } catch { return reply(400, { error: "body" }); }
  const slug = String(input.slug ?? "");
  if (!/^[a-z0-9-]{3,80}$/.test(slug)) return reply(400, { error: "slug" });

  // Coaches only, checked with the caller's own session.
  const asUser = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!, {
    global: { headers: { Authorization: request.headers.get("Authorization") ?? "" } },
  });
  const { data: viewer } = await asUser.rpc("letter_viewer");
  if (!viewer?.[0]?.is_coach) return reply(403, { error: "coach" });

  const { data: letter } = await asUser.from("letters").select("course,issue_no,week_no,stage,title").eq("slug", slug).maybeSingle();
  if (!letter) return reply(404, { error: "letter" });
  // One published letter of the same course as a tone reference, read from the database.
  const { data: refs } = await asUser.from("letters").select("slug").eq("course", letter.course).eq("status", "published").neq("slug", slug).order("issue_no").limit(1);
  const reference = refs?.[0]
    ? (await asUser.from("letter_contents").select("body_md").eq("slug", refs[0].slug).maybeSingle()).data?.body_md ?? ""
    : "";

  const draft = input.draft ?? {};
  const course = letter.course === "juns-corner" ? "준코너" : "기본기";
  const where = letter.course === "juns-corner"
    ? `준코너 ${letter.stage ? letter.stage + "단계 " : ""}${letter.issue_no}호`
    : `기본기 ${letter.week_no ?? letter.issue_no}주차`;
  const prompt = [
    `레터: ${where} (${course})`,
    reference ? `<tone_reference>\n${reference.slice(0, 6000)}\n</tone_reference>\n(문체와 구조만 참고하고 내용은 가져오지 않아요.)` : "",
    `<coach_memo>\n${String(input.memo ?? "").slice(0, 4000) || "(비어 있음)"}\n</coach_memo>`,
    `<draft>\n제목: ${draft.title ?? ""}\n부제: ${draft.subtitle ?? ""}\n\n${String(draft.body_md ?? "").slice(0, 20000)}\n\n연습:\n${JSON.stringify(draft.drills ?? [])}\n</draft>`,
    "규칙에 맞게 최종안을 만들어 주세요.",
  ].filter(Boolean).join("\n\n");

  const key = Deno.env.get("ANTHROPIC_API_KEY");
  if (!key) return reply(500, { error: "config" });
  const client = new Anthropic({ apiKey: key });
  try {
    const response = await client.beta.messages.parse({
      model: "claude-opus-5-5",
      max_tokens: 16000,
      output_config: { effort: "medium", format: betaZodOutputFormat(Draft) },
      betas: ["server-side-fallback-2026-07-01"],
      fallbacks: "default",
      system: RULES,
      messages: [{ role: "user", content: prompt }],
    });
    if (response.stop_reason === "refusal" || !response.parsed_output) return reply(502, { error: "model" });
    return reply(200, response.parsed_output);
  } catch (error) {
    if (error instanceof Anthropic.RateLimitError) return reply(429, { error: "busy" });
    if (error instanceof Anthropic.AuthenticationError) return reply(500, { error: "key" });
    if (error instanceof Anthropic.APIError) return reply(502, { error: "api", status: error.status });
    return reply(500, { error: "unknown" });
  }
});
