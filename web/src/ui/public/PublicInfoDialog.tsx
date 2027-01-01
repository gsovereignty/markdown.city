import { Modal } from "../components/Modal";

export function PublicInfoDialog({ open, onClose }: { open: boolean; onClose: () => void }) {
  if (!open) return null;
  return (
    <Modal title="What is Markdown City?" onClose={onClose} dialogClassName="public-info-dialog">
      <div className="public-info">
        <p>
          Markdown City is a calm place to write and publish Markdown documents. This page is a public document someone
          chose to share.
        </p>
        <p>
          Anyone can read a public document without an account. You can share the link, save a Markdown copy, or check
          who published it under “About this document.”
        </p>
        <p>
          Public documents are shared on an open network called Nostr, so they aren’t tied to a single website.
        </p>
        <div className="public-info-actions">
          <a className="btn btn-primary" href="#/">
            Start writing
          </a>
          <button type="button" className="btn" onClick={onClose}>
            Back to the document
          </button>
        </div>
      </div>
    </Modal>
  );
}
