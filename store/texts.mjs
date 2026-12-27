// The texts of MatPhoto in the App Store, as they stand in App Store Connect (docs/RELEASE.md › The App Store). `node store/texts.mjs` checks them against Apple's
// limits. A change is made here first. Nothing in here promises what the app does not do; the account for App Review is on the demo server only, never in here.
export const common = {
  bundle: 'info.schmoldt.matphoto', copyright: '2026 Matthias Schmoldt', categories: ['PHOTO_AND_VIDEO', 'UTILITIES'], colors: ['#c93a9d', '#a01677', '#4d0639'],
  urls: { support: 'https://matthix.de/matphoto-app', privacy: 'https://matthix.de/datenschutz#matphoto-app' },
  reviewNotes: `MatPhoto is the app of MatPhoto, a photo library that people run on a server of their own (github.com/Real-TTX/MatPhoto). For this review there is a demo server with free stock photos:

1. Enter the address demo-matphoto.schmoldt.it on the first page ("Connect server", German: "Server verbinden") and tap "Connect".
2. The app shows a code and opens the page of the server. Sign in there with the e-mail address and the password given above, check that the code is the same and tap "Allow" ("Erlauben").
3. Close the page. The app goes on by itself and shows the photos.

What to try: "Photos", "Albums" and "Explore" show the library; a tap on a photo opens it, the info button shows its place, camera and stars. "Backup" copies the photos of the iPhone to the server: choose the library "Familie" and tap "Back up now". Please use photos that may be seen by others, because everybody with the demo account sees them.

The demo server is ours and cannot be reached from there to anything else. Access to the photos is asked for only when somebody sets up the backup; they go to the connected server or NAS and nowhere else. The local network is used only when somebody connects a server or a NAS at home.

ABOUT THE APP (the questions of guideline 2.1)

Purpose and audience: for people and families who keep their photos on a server or a NAS of their own instead of in a cloud. The app shows and sorts that library and backs up the photos of the iPhone.

Account: none can be made in the app. An account on a MatPhoto server is given by the person who runs that server.

External services: none of ours. The app talks only to the MatPhoto server or the NAS the person connects; the map of a photo is Apple Maps. If the person who runs the server switches it on, faces are grouped on that server itself, without a cloud. No payment, no advertising, no analytics.

Regions: the same functions in all countries; English and German.

Regulated industry, protected material: none. The photos on the demo server are free stock photos.

In-app purchases: none. The app is free.`,
};

export const texts = {
  de: {
    name: 'MatPhoto',
    subtitle: 'Deine Fotos auf deinem Server',
    promotional: 'Alle Fotos und Videos an einem Ort, der dir gehört: das iPhone sichert auf deinen Server oder dein NAS, und du siehst alles von überall.',
    keywords: 'Fotosicherung,Backup,NAS,Mediathek,Alben,Bilder,Videos,Galerie,Originale,RAW,Live Photos,privat',
    description: `MatPhoto ist die App zu deiner eigenen Fotobibliothek: ansehen, ordnen und die Fotos des iPhone sichern.

DAS BRAUCHST DU
MatPhoto ist kein Cloud-Dienst. Die App verbindet sich mit einem MatPhoto-Server, den du selbst betreibst. Zum Sichern reicht auch ein Ordner auf deinem NAS. Mehr dazu steht auf github.com/Real-TTX/MatPhoto.

ANSEHEN
• Alle Fotos und Videos Tag für Tag, mit schnellem Sprung zu Monat und Jahr
• Alben und Listen, dazu Entdecken nach Personen, Orten, Ländern und Jahren
• Zu jedem Foto Aufnahmezeit, Kamera, Karte, Stichwörter und Sterne
• Was du gesehen hast, bleibt auch ohne Netz auf dem Gerät

SICHERN
• Alle Fotos des iPhone oder nur die Alben, die du auswählst
• Originale, auch RAW und Live Photos mit ihrem Video
• Auf einen MatPhoto-Server, auf ein NAS oder auf beides
• Uploads zum Server laufen weiter, wenn du die App verlässt
• Der Verlauf zeigt, was gesichert ist und was noch fehlt

ORDNEN
• Neue Fotos nach Zeit und Ort in Alben einsortieren, mit Vorschlägen zum Prüfen
• Favoriten, Sterne, Markierungen und Farben
• Teilen aus anderen Apps direkt in ein Album

IPAD UND WIDGETS
• Auf dem iPad mit Seitenleiste und Infos neben dem Foto
• Widgets: An diesem Tag, ein Foto nach deiner Wahl und der Stand der Sicherung

DEINE DATEN
• Deine Fotos gehen nur zu den Servern und NAS, die du selbst verbindest
• Keine Werbung, kein Tracking`,
    shots: {
      '1-photos': ['Alle Fotos, ganz bei dir', 'Deine Mediathek auf deinem eigenen Server'],
      '5-backup': ['Dein iPhone, gesichert', 'Auf den Server oder das NAS'],
      '2-albums': ['Alben, die Ordnung halten', 'Jede Reise an ihrem Platz'],
      '4-explore': ['Entdecken statt suchen', 'Nach Orten, Ländern und Jahren'],
      '3-info': ['Alles über ein Foto', 'Sterne, Kamera und Aufnahmeort'],
      '6-album': ['Eine Reise, ein Album', 'Alle Bilder dieser Tage beisammen'],
    },
    ipadShots: { '5-backup': ['Dein iPad, gesichert', 'Auf den Server oder das NAS'], '6-album': null },
  },
  en: {
    urls: { support: 'https://matthix.de/app-support-en#matphoto', privacy: 'https://matthix.de/app-privacy#matphoto' }, // (instead of the German pages above)
    name: 'MatPhoto',
    subtitle: 'Your photos on your server',
    promotional: 'All your photos and videos in a place that is yours: the iPhone backs up to your server or NAS, and you see everything from anywhere.',
    keywords: 'photo backup,NAS,library,albums,pictures,videos,gallery,originals,RAW,private,self-hosted',
    description: `MatPhoto is the app for your own photo library: look at your photos, sort them and back up your iPhone.

WHAT YOU NEED
MatPhoto is not a cloud service. The app connects to a MatPhoto server you run yourself. For the backup a folder on your NAS is enough. Read more at github.com/Real-TTX/MatPhoto.

LOOK
• All photos and videos day by day, with a quick jump to a month or a year
• Albums and lists, and Explore by people, places, countries and years
• For every photo the time, the camera, a map, keywords and stars
• What you have seen stays on the device without a network

BACK UP
• All photos of the iPhone, or only the albums you choose
• Originals, also RAW and Live Photos with their video
• To a MatPhoto server, to a NAS or to both
• Uploads to the server go on when you leave the app
• The history shows what is backed up and what is still missing

SORT
• Sort new photos into albums by time and place, with suggestions for you to check
• Favourites, stars, flags and colours
• Share from other apps straight into an album

IPAD AND WIDGETS
• On the iPad with a sidebar and the info beside the photo
• Widgets: On this day, a photo of your choice and the state of the backup

YOUR DATA
• Your photos go only to the servers and NAS you connect yourself
• No advertising, no tracking`,
    shots: {
      '1-photos': ['All your photos, all yours', 'Your library on your own server'],
      '5-backup': ['Your iPhone, backed up', 'To your server or your NAS'],
      '2-albums': ['Albums that keep order', 'Every trip in its place'],
      '4-explore': null, // (the API of MatPhoto names the countries in German, whatever the iPhone speaks)
      '3-info': ['Everything about a photo', 'Stars, camera and place'],
      '6-album': ['One trip, one album', 'All the pictures of those days together'],
    },
    ipadShots: { '5-backup': ['Your iPad, backed up', 'To your server or your NAS'], '6-album': null },
  },
};

const limits = { name: 30, subtitle: 30, promotional: 170, keywords: 100, description: 4000 };

export function check() {
  const problems = [];
  for (const [code, t] of Object.entries(texts)) {
    for (const [field, limit] of Object.entries(limits)) if ([...t[field]].length > limit) problems.push(`${code}.${field}: ${[...t[field]].length} of ${limit}`);
    const taken = new Set(`${t.name} ${t.subtitle}`.toLowerCase().split(/[^\p{L}\p{N}]+/u));
    for (const word of t.keywords.split(',')) if (taken.has(word.toLowerCase())) problems.push(`${code}.keywords: "${word}" is in the name or the subtitle already`);
  }
  if ([...common.reviewNotes].length > 4000) problems.push('reviewNotes');
  return problems;
}

if (process.argv[1]?.endsWith('texts.mjs')) {
  const problems = check();
  if (process.argv[2] === 'json') console.log(JSON.stringify({ common, texts }));
  else for (const [code, t] of Object.entries(texts)) {
    console.log(`\n===== ${code}`);
    for (const field of Object.keys(limits)) console.log(`--- ${field} (${[...t[field]].length}/${limits[field]})\n${t[field]}`);
  }
  if (problems.length) { console.error('\n' + problems.join('\n')); process.exit(1); }
}
