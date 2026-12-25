import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";
import { resolveBrowserDownload } from "../public/download_client.js";

const manifest = JSON.parse(
  readFileSync(new URL("../download.json", import.meta.url)),
);
const asset = manifest.assets[0];
const address =
  "https://bhpan.buaa.edu.cn/storage/synthetic.apk?Expires=2000000000&Signature=synthetic";

function upstream({ size = asset.size } = {}) {
  const calls = [];
  const send = async (url, init) => {
    calls.push({ url, ...init });
    assert.equal(init.headers.get("Authorization"), "Bearer synthetic-token");
    assert.equal(init.redirect, "error");
    assert.equal(init.credentials, "omit");
    if (url.endsWith("/entry-item"))
      return Response.json([{ id: "gns://synthetic-root" }]);
    assert.equal(init.method, "POST");
    assert.equal(init.headers.get("Content-Type"), "application/json");
    if (url.endsWith("/dir/list")) {
      assert.deepEqual(JSON.parse(init.body), {
        by: "name",
        docid: "gns://synthetic-root",
        sort: "asc",
      });
      return Response.json({
        dirs: [],
        files: [{ name: asset.name, docid: "gns://synthetic-file", size }],
      });
    }
    assert.ok(url.endsWith("/file/osdownload"));
    assert.deepEqual(JSON.parse(init.body), {
      docid: "gns://synthetic-file",
      authtype: "QUERY_STRING",
    });
    return Response.json({ authrequest: ["GET", address] });
  };
  return { send, calls };
}

test("浏览器使用分享 Token 直接查询目录和申请下载地址", async () => {
  const mock = upstream();
  assert.equal(
    await resolveBrowserDownload(asset, "synthetic-token", mock.send),
    address,
  );
  assert.equal(mock.calls.length, 3);
  assert.ok(
    mock.calls.every((call) =>
      call.url.startsWith("https://bhpan.buaa.edu.cn/api/efast/"),
    ),
  );
});

test("浏览器发现文件大小不符时不申请下载授权", async () => {
  const mock = upstream({ size: 1 });
  await assert.rejects(
    resolveBrowserDownload(asset, "synthetic-token", mock.send),
    /大小不符/,
  );
  assert.equal(mock.calls.length, 2);
});

test("浏览器网络失败时直接报告，不自动重试", async () => {
  let calls = 0;
  await assert.rejects(
    resolveBrowserDownload(asset, "synthetic-token", () => {
      calls += 1;
      throw new TypeError("Failed to fetch");
    }),
  );
  assert.equal(calls, 1);
});
