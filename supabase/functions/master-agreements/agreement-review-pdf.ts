// A new review format must never silently replace immutable prior evidence.
const PDF_RENDERING_REVISION = 'order-form-v3';
export function revisionedPdfPath(tenantId: string, packageId: string, artifactKind: 'review_pdf' | 'executed_pdf'): string {
  return `${tenantId}/${packageId}/${artifactKind}-${PDF_RENDERING_REVISION}.pdf`;
}
type Review = { id: unknown; storage_path: unknown; package_fingerprint: unknown; pdf_sha256: unknown };
export function currentReviewEvidence(review: Review | null, tenantId: string, packageId: string, fingerprint: string): { reviewed_pdf_artifact_id: string; reviewed_pdf_sha256: string } {
  if (!review || typeof review.id !== 'string' || !review.id
    || review.package_fingerprint !== fingerprint
    || review.storage_path !== revisionedPdfPath(tenantId, packageId, 'review_pdf')
    || typeof review.pdf_sha256 !== 'string' || !/^[a-f0-9]{64}$/.test(review.pdf_sha256)) {
    throw new Error('Review the standalone current Order Form PDF before confirming the purchase');
  }
  return { reviewed_pdf_artifact_id: review.id, reviewed_pdf_sha256: review.pdf_sha256 };
}

export function assertReviewedPdfEvidence(expected: { reviewed_pdf_artifact_id: string; reviewed_pdf_sha256: string }, artifactId: unknown, pdfSha256: unknown) {
  if (artifactId !== expected.reviewed_pdf_artifact_id || pdfSha256 !== expected.reviewed_pdf_sha256) {
    throw new Error('Review the exact current Order Form PDF before confirming the purchase');
  }
}
