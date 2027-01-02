import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import test from "node:test";
import ts from "typescript";

const backendRoot = fileURLToPath(new URL("../", import.meta.url));
const source = readFileSync(`${backendRoot}src/index.ts`, "utf8");
const start = source.indexOf("function canonicalCodeKey");
const end = source.indexOf("function parse123avEpisodes", start);
assert.ok(start >= 0 && end > start, "123AV 搜索卡片解析函数必须存在");

// 直接执行生产源码中的函数片段；仅替换与本合同无关的 HTML 清洗和 URL 拼接依赖。
const fixtureSource = `
function parseCode(code) { return code.trim().toUpperCase(); }
function cleanHtmlText(value) { return value.replace(/<[^>]*>/g, " ").replace(/\\s+/g, " ").trim(); }
function absoluteUrl(value) { return value; }
${source.slice(start, end)}
export { find123avSearchCard };
`;
const compiled = ts.transpileModule(fixtureSource, {
  compilerOptions: { target: ts.ScriptTarget.ES2022, module: ts.ModuleKind.ESNext },
}).outputText;
const moduleURL = `data:text/javascript;base64,${Buffer.from(compiled).toString("base64")}`;
const { find123avSearchCard } = await import(moduleURL);

const card = (href, title) => `<a href="${href}" class="card__link"><span>${title}</span></a>`;

test("畸形百分号编码只跳过坏卡片，不中断后续有效搜索结果", () => {
  const html = card("/cn/v/%E0%A4%A", "SSIS-001 坏编码") + card("/cn/v/ssis-001", "SSIS-001 有效条目");
  const result = find123avSearchCard(html, "SSIS-001");
  assert.equal(result?.slug, "ssis-001");
  assert.equal(result?.title, "SSIS-001 有效条目");
});

test("正常百分号编码仍按原合同解码并匹配", () => {
  const result = find123avSearchCard(card("/cn/v/SSIS%2D001", "SSIS-001 正常条目"), "SSIS-001");
  assert.equal(result?.slug, "SSIS-001");
  assert.equal(result?.title, "SSIS-001 正常条目");
});
