# VoiceLifter

VoiceLifter è un mixer per microfono su macOS con dinamica vocale integrata, supporto Audio Unit e un'uscita selezionabile come microfono in altre app. Comprende un driver AudioServerPlugIn HAL e un'app SwiftUI. L'app e il dispositivo virtuale compaiono come **Processed Microphone** in questa build. Restano da verificare la latenza completa, la stabilità prolungata, la compatibilità con altri Audio Unit e la deriva a lungo termine.

## Compilazione e verifiche

Servono macOS su Apple Silicon, Command Line Tools e SDK macOS. Nessuna dipendenza di rete:

```sh
make driver app
make test test-vocal-offline test-driver test-bundle
```

Il build produce `build/ProcessedMicrophone.driver` e `build/ProcessedMicrophone.app`, entrambi arm64, con firma ad hoc e versione minima di destinazione macOS 13. Non è previsto un pacchetto di installazione firmato o notarizzato. `test-driver` verifica direttamente l'implementazione C, senza HAL, compresi formati del segnale, due lettori e callback da 128 e 512 frame; `test-bundle` carica l'eseguibile del bundle e interroga la factory. `make test` verifica il loopback e la dinamica con segnali sintetici a 44,1 e 48 kHz; `make test-vocal-offline` istanzia l'Audio Unit e verifica un render stereo offline con AVAudioEngine. Questi test non simulano lo scheduling del server audio.

Con il driver installato e l'app ferma, `make probe` esegue un test sul solo dispositivo virtuale senza cambiarne frequenza o proprietà. Scrive un livello costante con marker non musicali distinti e confronta i timestamp di campionamento di scrittura e lettura; inoltre controlla il ritorno al silenzio dopo la fermata del writer. Chiudere o fermare altri produttori diretti verso il dispositivo durante la prova: possono alterare marker e silenzio. Il risultato è lo scarto sulla timeline del dispositivo virtuale, **non** la latenza dal microfono alla destinazione, né una misura della latenza fisica.

## Driver e risultato del test

Il dispositivo si chiama **Processed Microphone**, UID `it.processedmicrophone.loopback.device`. Espone input e output stereo Float32 interleaved, con frequenze nominali 44,1 e 48 kHz, inizialmente 48 kHz. L'input può essere selezionato come dispositivo predefinito; l'output non è idoneo come dispositivo predefinito audio o di sistema. Il buffer è preallocato e indicizzato sul tempo della periferica, con un writer `WriteMix` e lettori indipendenti; i campioni assenti sono silenziosi. Cambi di frequenza e riavvio del clock invalidano l'epoca precedente.

Il driver attuale usa un offset interno di **256 frame** (5,805 ms a 44,1 kHz; 5,333 ms a 48 kHz). La build è stata installata e caricata da `coreaudiod` su Apple Silicon con macOS 26.6.2. A 44,1 kHz e 512 frame HAL, il probe ha abbinato 22 marker su 22 con scarto min/medio/max di 256 frame (5,805 ms); una successiva ripetizione ha osservato 169 callback consecutivi silenziosi dopo l'arresto del writer. È una misura del solo loopback virtuale, non della latenza completa. I test diretti coprono anche blocchi di 128 e 512 frame, senza simulare lo scheduling HAL; il comportamento in altre condizioni resta da verificare.

Il codice delle proprietà e dell'interfaccia HAL deriva dal campione Apple [Creating an Audio Server Driver Plug-in](https://docs-assets.developer.apple.com/published/430ad6501f6f/CreatingAnAudioServerDriverPlugIn.zip); la licenza è conservata in `Driver/APPLE-LICENSE.txt` e nel bundle. I controlli dimostrativi inattivi del campione non sono pubblicati.

## App e uso

Aprire `build/ProcessedMicrophone.app` con `open build/ProcessedMicrophone.app` e autorizzare il microfono. L'app seleziona il microfono per UID, allinea la frequenza nominale del solo dispositivo virtuale a quella del microfono se supportata e crea un dispositivo aggregato privato, con compensazione della deriva richiesta per il microfono. Non cambia la frequenza del microfono né i dispositivi predefiniti. L'aggregato viene rimosso all'arresto della route.

Il mixer mostra i livelli di ingresso e uscita, gli indicatori di clip e la riduzione di guadagno della dinamica. Selezionare il microfono, scegliere eventualmente un effetto AU aggiuntivo e premere **Avvia**; in Meet, Slack o un'altra app selezionare **Processed Microphone** come ingresso. Premere **Ferma** per interrompere la route. Il percorso effetti è dinamica vocale integrata → eventuale AU aggiuntiva. Sono disponibili bypass effetti, muto e inspector dei parametri dell'AU aggiuntiva.

L'icona microfono nella barra dei menu apre un pannello rapido con meter di ingresso e uscita, riduzione di guadagno, Gate, Comp, Gain, Master, Mute e Bypass. Il pannello e il mixer condividono la stessa route e gli stessi valori.

Nella sezione **Dinamica vocale**, **Gate** regola la soglia dell'espansore verso il basso (OFF a −96 dB), **Comp** aumenta la compressione spostandosi da 0 a −36 dB, e **Gain** attenua l'uscita e imposta il limite di picco tra 0 e −36 dB. Il pulsante **Link Comp / Gain** sposta le due manopole insieme, entro i rispettivi limiti. L'indicatore di riduzione combina espansione e compressione prima del makeup automatico. Il bypass porta gradualmente al segnale diretto, mantenendo il ritardo dello stadio.

La dinamica è un'implementazione indipendente: usa una curva soft-knee approssimata, makeup automatico, rilevamento stereo collegato e limitazione dei picchi con lookahead. I parametri e le curve non sono una riproduzione esatta né sono stati verificati con un null test. Il comportamento pubblico che ha ispirato il progetto è descritto nella [guida ufficiale](https://assets.wavescdn.com/pdf/plugins/renaissance-vox.pdf); le [specifiche ufficiali](https://www.waves.com/plugins/renaissance-vox) riportano 64 campioni di latenza nativa a 44,1 e 48 kHz. L'osservazione sul rilascio nel [post 19 della discussione Gearspace](https://gearspace.com/threads/rvox-what-is-it-doing.400014/) è aneddotica, non una specifica del produttore. Lo stadio integrato introduce **64 frame**: circa 1,451 ms a 44,1 kHz o 1,333 ms a 48 kHz. Questo ritardo è separato dai 256 frame del loopback del driver e non rappresenta la latenza completa della route.

Una prova della build aggiornata in Applicazioni ha usato il microfono mono del MacBook Air a 44,1 kHz con buffer da 128 frame per l’aggregato e per il dispositivo virtuale. Con la dinamica integrata attiva, un client Core Audio indipendente ha rilevato segnale in 173 callback su 173. Nella stessa sessione il meter di ingresso ha continuato a muoversi mentre il muto ha portato il meter di uscita al fondo scala.

Nella versione precedente, un client indipendente ha ricevuto segnale in 172 callback su 172 con EQ e dinamica Apple. Sono stati verificati anche il passaggio attraverso Neutron 5 Compressor e il ripristino di un parametro dopo il riavvio della route. Su quella build, letture rapide di `top` per il solo processo app indicavano circa 16,5–20,1% di un core con effetti Apple e 33,7–44,6% con Neutron. Chiamate Meet/Slack, uso prolungato, altri AU e deriva a lungo termine restano da verificare.

## Installazione e rimozione

Per installare o aggiornare il driver, compilare il progetto e chiudere le app audio. L'installazione richiede privilegi amministrativi. Il riavvio di `coreaudiod` interrompe temporaneamente l'audio.

```sh
make driver app
sudo rm -rf /Library/Audio/Plug-Ins/HAL/ProcessedMicrophone.driver
sudo ditto build/ProcessedMicrophone.driver /Library/Audio/Plug-Ins/HAL/ProcessedMicrophone.driver
sudo chown -R root:wheel /Library/Audio/Plug-Ins/HAL/ProcessedMicrophone.driver
sudo killall coreaudiod
open build/ProcessedMicrophone.app
```

Per disinstallare il driver, fermare prima la route e poi eseguire:

```sh
sudo rm -rf /Library/Audio/Plug-Ins/HAL/ProcessedMicrophone.driver
sudo killall coreaudiod
```

Il bundle nel build non aggiorna automaticamente quello installato. La firma è ad hoc: firma per distribuzione e notarizzazione non sono state eseguite. Per misurare la latenza completa occorre acquisire un riferimento fisico e l'uscita virtuale, correlarne gli eventi e riportare hardware, frequenza e buffer; questa misura non è ancora stata fatta.
