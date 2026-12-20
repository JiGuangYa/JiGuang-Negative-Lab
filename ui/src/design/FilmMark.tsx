// The same exposure on orange film and developed under glass. Render at
// device resolution, with the foreground frame tinted by the user's accent.
export function FilmMark() {
  return (
    <svg aria-hidden="true" width="236" height="160" viewBox="0 0 236 160" fill="none">
      <defs>
        <linearGradient id="base" x2=".25" y2="1">
          <stop stopColor="#ffcc80" />
          <stop offset=".64" stopColor="#e06c31" />
          <stop offset="1" stopColor="#98371e" />
        </linearGradient>
        <linearGradient id="sky" x2=".8" y2="1">
          <stop stopColor="var(--accent)" />
          <stop offset="1" stopColor="#ffe5b3" />
        </linearGradient>
        <linearGradient id="rim" x2=".75" y2="1">
          <stop stopColor="white" />
          <stop offset=".45" stopColor="white" stopOpacity=".25" />
          <stop offset="1" stopColor="white" stopOpacity=".76" />
        </linearGradient>
        <pattern id="holes" width="16" height="84" patternUnits="userSpaceOnUse">
          <rect x="4" y="3" width="8" height="6" rx="1.6" fill="white" />
        </pattern>
        <mask id="film">
          <rect width="160" height="96" rx="6" fill="white" />
          <path
            d="M0 6H160 M0 90H160"
            stroke="black"
            strokeWidth="6"
            strokeDasharray="8"
            strokeDashoffset="-4"
          />
        </mask>
        <path id="ridge" d="M10 72L51 34Q54 31 57 34L81 54L97 43Q100 41 103 44L150 81H10Z" />
        <path id="near" d="M10 74Q52 55 88 63T150 53V82H10Z" />
      </defs>
      <g transform="translate(17 38) rotate(-12 80 48)" mask="url(#film)">
        <rect width="160" height="96" fill="url(#base)" />
        <rect x="10" y="14" width="140" height="68" rx="2" fill="#772f20" />
        <use href="#ridge" fill="#df7134" />
        <use href="#near" fill="#ffb762" />
      </g>
      <g transform="translate(60 32) rotate(10 80 48)">
        <rect
          width="160"
          height="96"
          rx="8"
          fill="#172036"
          fillOpacity=".92"
          stroke="url(#rim)"
          strokeWidth="2"
        />
        <rect width="160" height="96" fill="url(#holes)" opacity=".7" />
        <rect x="10" y="14" width="140" height="68" rx="2" fill="url(#sky)" />
        <circle cx="119" cy="35" r="12" fill="#fff9df" />
        <use href="#ridge" fill="#392956" fillOpacity=".68" />
        <use href="#near" fill="#211636" fillOpacity=".84" />
        <path d="M10 14H94L48 82H10Z" fill="white" fillOpacity=".1" />
      </g>
    </svg>
  )
}
