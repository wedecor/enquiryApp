import { describe, it } from "node:test";
import assert from "node:assert/strict";
import {
  enquiryImagePath,
  enquiryImageSources,
  parseDownloadUrl,
  parseEnquiryImagePath,
  storagePathFromDownloadUrl,
} from "../src/enquiryImages";

const url = (path: string, bucket = "wedecorenquries.appspot.com") =>
  `https://firebasestorage.googleapis.com/v0/b/${bucket}/o/${encodeURIComponent(path)}?alt=media&token=abc`;

describe("enquiryImages (pure)", () => {
  it("derives bucket + path from download URLs", () => {
    assert.deepEqual(parseDownloadUrl(url("enquiries/e1/images/1_a b.jpg")), {
      bucket: "wedecorenquries.appspot.com",
      path: "enquiries/e1/images/1_a b.jpg",
    });
    assert.equal(
      storagePathFromDownloadUrl("http://127.0.0.1:9199/v0/b/demo/o/enquiries%2Fe1%2Fimages%2Fx.png?alt=media"),
      "enquiries/e1/images/x.png",
    );
    assert.equal(storagePathFromDownloadUrl("https://example.com/photo.jpg"), null);
    assert.equal(storagePathFromDownloadUrl("a.jpg"), null);
  });

  it("validates enquiry image paths", () => {
    assert.equal(enquiryImagePath("e1", "1_a.jpg"), "enquiries/e1/images/1_a.jpg");
    assert.deepEqual(parseEnquiryImagePath("enquiries/e1/images/1_a.jpg"), { enquiryId: "e1", fileName: "1_a.jpg" });
    assert.equal(parseEnquiryImagePath("enquiries/e1/images/"), null);
    assert.equal(parseEnquiryImagePath("enquiries/e1/images/a/b.jpg"), null);
    assert.equal(parseEnquiryImagePath("attachments/e1/a.jpg"), null);
    assert.equal(parseEnquiryImagePath(`enquiries/e1/images/${"x".repeat(300)}`), null);
  });

  it("combines imagePaths with legacy URLs without duplicates", () => {
    const sources = enquiryImageSources({
      imagePaths: ["enquiries/e1/images/2.jpg"],
      images: [url("enquiries/e1/images/1.jpg"), url("enquiries/e1/images/2.jpg"), "https://example.com/x.png", ""],
    });
    assert.deepEqual(sources.paths, ["enquiries/e1/images/2.jpg", "enquiries/e1/images/1.jpg"]);
    assert.deepEqual(sources.urlsWithoutPath, ["https://example.com/x.png"]);
    assert.deepEqual(enquiryImageSources(undefined), { paths: [], urlsWithoutPath: [] });
  });
});
