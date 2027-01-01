type IconProps = { className?: string };

function iconClass(base: string, className?: string): string {
  return className ? base + " " + className : base;
}

export function PublicSeal({ className }: IconProps) {
  return (
    <svg
      className={iconClass("public-seal", className)}
      viewBox="0 0 24 24"
      width="20"
      height="20"
      fill="none"
      aria-hidden="true"
      focusable="false"
    >
      <rect x="3" y="3" width="18" height="18" rx="4.5" stroke="currentColor" strokeWidth="1.6" />
      <path
        d="M7.5 15.5V8.5L12 12l4.5-3.5v7"
        stroke="currentColor"
        strokeWidth="1.7"
        strokeLinecap="round"
        strokeLinejoin="round"
      />
    </svg>
  );
}

export function PublicVerifiedMark({ className }: IconProps) {
  return (
    <svg
      className={iconClass("public-verified-icon", className)}
      viewBox="0 0 20 20"
      width="16"
      height="16"
      fill="none"
      aria-hidden="true"
      focusable="false"
    >
      <circle cx="10" cy="10" r="8" fill="currentColor" />
      <path
        className="public-verified-check"
        d="M6 10.2l2.6 2.6L14 7.4"
        strokeWidth="1.8"
        strokeLinecap="round"
        strokeLinejoin="round"
      />
    </svg>
  );
}

export function PublicShareIcon({ className }: IconProps) {
  return (
    <svg
      className={iconClass("public-share-icon", className)}
      viewBox="0 0 20 20"
      width="16"
      height="16"
      fill="none"
      aria-hidden="true"
      focusable="false"
    >
      <path d="M10 2.5v10" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round" />
      <path d="M6.2 6.1 10 2.5l3.8 3.6" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round" strokeLinejoin="round" />
      <path
        d="M4.5 10.5v4.2c0 1 .8 1.8 1.8 1.8h7.4c1 0 1.8-.8 1.8-1.8v-4.2"
        stroke="currentColor"
        strokeWidth="1.6"
        strokeLinecap="round"
        strokeLinejoin="round"
      />
    </svg>
  );
}

export function PublicMoonIcon({ className }: IconProps) {
  return (
    <svg
      className={iconClass("public-theme-icon", className)}
      viewBox="0 0 20 20"
      width="16"
      height="16"
      fill="none"
      aria-hidden="true"
      focusable="false"
    >
      <path
        d="M15.8 12.2A6.4 6.4 0 0 1 7.8 4.2a6.8 6.8 0 1 0 8 8Z"
        stroke="currentColor"
        strokeWidth="1.5"
        strokeLinecap="round"
        strokeLinejoin="round"
      />
    </svg>
  );
}

export function PublicSunIcon({ className }: IconProps) {
  return (
    <svg
      className={iconClass("public-theme-icon", className)}
      viewBox="0 0 20 20"
      width="16"
      height="16"
      fill="none"
      aria-hidden="true"
      focusable="false"
    >
      <circle cx="10" cy="10" r="3.3" stroke="currentColor" strokeWidth="1.5" />
      <path
        d="M10 2.2v1.7M10 16.1v1.7M2.2 10h1.7M16.1 10h1.7M4.5 4.5l1.2 1.2M14.3 14.3l1.2 1.2M15.5 4.5l-1.2 1.2M5.7 14.3l-1.2 1.2"
        stroke="currentColor"
        strokeWidth="1.5"
        strokeLinecap="round"
      />
    </svg>
  );
}
