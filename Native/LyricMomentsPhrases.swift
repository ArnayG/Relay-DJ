import Foundation

/// A small, local lexicon of visual actions. Trigger sequences contain no
/// song IDs. Remixes and live covers use the timing of their own words.
enum LyricPhrases {
    struct Rule {
        let pattern:[String]
        let act:LyricMoment.Act
        let weight:Int
    }
    static func token(_ raw:String)->String {
        // Accent folding in Latin languages, preserving Devanagari and
        // Gurmukhi vowel signs. Apostrophes may vary by lyric provider.
        let latin=raw.unicodeScalars.allSatisfy{$0.value<0x900 || $0.value>0xdff}
        let text=latin ? raw.folding(options:[.diacriticInsensitive,.widthInsensitive],locale:nil):raw
        return String(text.lowercased().unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || CharacterSet.nonBaseCharacters.contains($0)
        })
    }
    static let rules:[String:[Rule]] = {
        var result=[String:[Rule]]()
        func add(_ act:LyricMoment.Act,_ phrases:String,_ weight:Int=8) {
            for phrase in phrases.split(separator:"|") {
                let pattern=phrase.split(separator:" ").map{token(String($0))}
                guard let last=pattern.last,!last.isEmpty else{continue}
                result[last,default:[]].append(Rule(pattern:pattern,act:act,weight:weight))
            }
        }
        add(.release,"off with your head|off with your heads|off with their heads|off with his head|off with her head",100)
        add(.tumble,"heads will roll|heads roll|rolling rolling|rollin rollin|on a roll|rock and roll|rock n roll|rueda|gira gira",24)
        add(.detonate,"firework|fireworks|explode|explosion|dynamite|kaboom|big bang|boom boom|fuegos artificiales|diwali|पटाखा|patakha",23)
        add(.halo,"halo|angel|angels|heaven|heavens|paradise|paraiso|swarg|jannat|जन्नत|रब|रब्ब|ਰੱਬ")
        add(.disco,"disco|dance floor|dancefloor|dancing|dance dance|lets dance|wanna dance|just dance|baila|baile|bailar|perreo|perreando|naach|nach|nachde|bhangra|नाच|नाचो|नाचे|नाचूँ|ਨੱਚ|ਨੱਚਦੇ|ਨਚਦੀ",14)
        add(.clink,"champagne|bottles|bottle|pour it up|drink up|shots shots|toast|raise your glass|tequila|whiskey|vodka|cerveza|botella|copa|daaru|daru|sharaab|sharab|peene|दारू|शराब|पीने|ਦਾਰੂ|ਸ਼ਰਾਬ",13)
        add(.dial,"call me|call you|pick up the phone|telephone|phone|ring ring|hotline|llama|llamame|telefono|फोन|फ़ोन|फिर बुला|ਫੋਨ")
        add(.shutter,"photo|picture|photograph|snapshot|camera|flashing lights|paparazzi|fotos|foto|fotito|vista|tasveer|तस्वीर|फोटो|ਫੋਟੋ",18)
        add(.iris,"eyes|eye to eye|look at me|close your eyes|see you|watch me|ojos|mirada|mira|mirame|aankh|aankhon|aankhein|ankh|akh|akhan|akkh|naina|nazar|आंख|आँखें|आंखें|आँखों|आंखों|नैना|नज़र|नजर|ਅੱਖ|ਅੱਖਾਂ|ਨੈਣ")
        add(.tears,"tear drops|teardrops|tears|crying|dont cry|make me cry|lagrimas|llorar|llorando|ansoo|आँसू|रोना|ਰੋਣਾ")
        add(.heart,"heart|hearts|love you|love me|in love|found love|falling in love|corazón|amor|te amo|quererte|dil|dilon|pyaar|pyar|ishq|mohabbat|dilbar|दिल|दिलों|इश्क़|इश्क|प्यार|मोहब्बत|ਦਿਲ|ਪਿਆਰ|ਇਸ਼ਕ",6)
        add(.split,"broken heart|break my heart|break your heart|heartbreak|heart breaks|shattered|fall apart|break apart|corazon roto|broke my heart|dil toot|टूट गया|दिल तोड़|ਦਿਲ ਤੋੜ",24)
        add(.disco,"강남스타일|강남 스타일",22)
        add(.heart,"true love|my love|love love",6)
        add(.pulse,"good feeling|feeling feeling",12)
        add(.lightning,"omen",9)
        add(.pulse,"heart beat|heartbeat|beating|pumping|pulse|alive|life|zinda|dhadkan|dhadak|धड़कन|ज़िंदा|जान|ਜਾਨ|latido")
        add(.ignite,"fire|flames|flame|burn|burning|burn it up|hot hot|heat|on fire|fuego|quemando|caliente|aag|jalte|jala|आग|जला|जलता|ਅੱਗ")
        add(.lightning,"thunder|lightning|storm|electric|electricity|power|shock|trueno|tormenta|bijli|bijlee|बिजली|ਬਿਜਲੀ",14)
        add(.rain,"rain|raining|umbrella|pouring|make it rain|lluvia|llueve|barsaat|barish|baarish|paani|pani|बारिश|बरसात|पानी|बरसे|ਪਾਣੀ")
        add(.snow,"snow|snowing|snowman|winter|freeze|frozen|ice cold|cold|helado|frio|hielo|baraf|thand|बर्फ़|बर्फ|ठंडी|ਠੰਡ")
        add(.moon,"moon|moonlight|midnight|all night|last night|night sky|luna|la noche|noche|raat|raaton|chand|chaand|chaandni|रात|रातों|चाँद|चांद|रातें|ਰਾਤ|ਚੰਨ")
        add(.sunrise,"sunrise|morning|dawn|sunshine|sun|sunset|wake me up|rise up|amanecer|el sol|manana|subah|suraj|sooraj|सूरज|सुबह|सवेरा|ਸੂਰਜ")
        add(.stars,"stars|star|starlight|shooting star|sky|skies|galaxy|universe|estrella|estrellas|cielo|sitaare|sitare|taare|aasman|aasmaan|asman|सितारे|तारे|आसमान|तारा|ਤਾਰੇ|ਅਸਮਾਨ")
        add(.planet,"world|earth|globe|around the world|mundo|planeta|duniya|dunia|jahaan|दुनिया|जहाँ|जहान|ਦੁਨੀਆ|ਜਹਾਨ")
        add(.flight,"fly|flying|plane|airplane|airplanes|wings|higher|so high|in the air|volar|vuela|pajaro|udna|udaan|उड़|पंख|उड़ान|उड़ता|ਉੱਡ")
        add(.space,"rocket|rocket ship|outer space|space|take off|lift off|mars|astronaut|satellite|espacio|cohete|chaand pe",14)
        add(.tide,"ocean|sea|wave|waves|beach|tide|underwater|swim|swimming|drowning|drown|water|waterfall|playa|olas|el mar|agua|samandar|sagar|समंदर|सागर|लहर|ਸਮੁੰਦਰ")
        add(.bloom,"rose|roses|garden|flower|flowers|bloom|flor|flores|gulab|phool|khil|फूल|गुलाब|खिले|ਫੁੱਲ|ਗੁਲਾਬ",15)
        add(.rings,"wedding|marry me|married|put a ring|engaged|forever|anillo|boda|shaadi|shadi|vyah|vyaah|kangan|chudi|शादी|कंगन|चूड़ियाँ|ਵਿਆਹ|ਚੂੜੀਆਂ")
        add(.key,"key|keys|lock|locked|unlock|open up|llave|puerta abierta|chaabi|tala|चाबी|ताला")
        add(.clock,"time|clock|tick tock|tik tok|tonight|hours|minutes|seconds|running out|one more time|tiempo|ahora|hora|waqt|waqat|samay|pal pal|वक़्त|वक्त|समय|पल पल|ਸਮਾਂ",4)
        add(.coins,"money|cash|dollars|dollar|million|billion|gold|rich|bank|dinero|plata|oro|billetes|paisa|paise|sona|पैसा|पैसे|सोना|ਪੈਸੇ|ਸੋਨਾ")
        add(.paper,"paper|letters|letter|book|stories|story|pages|writing|written|words|read my|papel|libro|kahani|chitthi|कहानी|किताब|लिखा|कागज़|ਕਹਾਣੀ")
        add(.crown,"king|queen|royal|throne|crown|princess|ruler|rey|reina|corona|raja|rani|maharani|badshah|रानी|राजा|बादशाह|ਰਾਜਾ|ਰਾਣੀ",14)
        add(.jewel,"diamonds|diamond|jewels|jewelry|crystal|shining|shine bright|diamante|diamantes|heera|jhumka|jhumke|chamke|हीरा|झुमका|चमके|ਹੀਰਾ|ਝੁਮਕੇ",15)
        add(.doors,"door|doors|windows|window|come home|go home|back home|leave me|goodbye|adios|puerta|ghar|darwaza|ghar aa|घर|दरवाज़ा|ਘਰ")
        add(.dice,"luck|lucky|dice|poker|casino|roulette|bet|gamble|game|chance|suerte|juego|khel|kismat|खेल|किस्मत|ਕਿਸਮਤ")
        add(.vinyl,"music|song|songs|record|records|dj|turntables|remix|play it|sound|música|cancion|reggaeton|gaana|gana|गाना|संगीत|ਗੀਤ|ਗਾਣਾ")
        add(.radio,"radio|loud|louder|bass|speakers|boom box|beat drop|drop the bass|turn it up|súbelo|sonido|dhol|dholak|ढोल|बजा|ਢੋਲ",14)
        add(.meters,"beat|rhythm|groove|rock|rocking|funk|hands up|hands in the air|everybody|crowd|clap|applause|ritmo|todo el mundo|haath upar|हाथ ऊपर|ਤਾਲ")
        add(.bounce,"jump|jumping|bounce|hop|up and down|get up|stand up|jump around|salta|arriba|nachdi|naachna|नच|उछल|ਨੱਚਦੀ|ਭੰਗੜਾ")
        add(.fall,"fall|falling|falling down|let me down|drop|drop it|down down|go down|get down|baja|abajo|caer|gir|girna|गिर|गिरा|ਡਿੱਗ")
        add(.spin,"round and round|around|spin|spinning|upside down|turn around|circles|round|twist|flip|vuelta|dando vueltas|gira|ghoom|चक्कर|घूम|ਗੇੜ")
        add(.stop,"stop|pause|red light|traffic|slow down|freno|alto|ruk|ruko|रुक|रुको|ਰੁਕ")
        add(.rewind,"rewind|again and again|back to back|go back|take me back|bring it back|play it again|one more|otra vez|vuelve|phir se|फिर से|बार बार|ਫੇਰ")
        add(.drive,"drive|driving|ride|riding|car|cars|wheels|road|highway|speed|fast|race|racing|motor|carro|coche|calle|gaddi|gaadi|gadi|गाड़ी|गड्डी|ਗੱਡੀ|ਕਾਰ")
        add(.city,"city|town|downtown|street|streets|club|clubs|house|building|ciudad|barrio|discoteca|shehar|shahar|gali|शहर|गली|ਸ਼ਹਿਰ|ਗਲੀ")
        add(.neon,"lights|light|bright|blinding|glow|neon|flash|shine|colours|colors|red|blue|green|pink|purple|black|luz|luces|azul|rojo|rang|roshni|रंग|रोशनी|रौशनी|ਰੰਗ")
        add(.balloons,"party|birthday|celebrate|celebration|confetti|fiesta|cumpleanos|happy birthday|jashn|जश्न|पार्टी|ਪਾਰਟੀ")
        add(.kiss,"kiss|kissing|lips|smile|mouth|beso|besos|boca|besame|labios|honth|chumma|muskaan|होंठ|मुस्कान|चुम्मा|ਬੁੱਲ੍ਹ")
        add(.echo,"echo|echoes|voice|sing|singing|scream|shout|speak|tell me|talk to me|can you hear me|canta|cantar|dime|awaz|aawaaz|sun le|सुन ले|सुना|आवाज़|ਬੋਲ",5)
        add(.butterflies,"butterfly|butterflies|free|freedom|let it go|let me go|let go|breathe|breath|libre|mariposa|azad|titli|साँस|आज़ाद|तितली|ਤਿਤਲੀ")
        add(.dream,"dreams|dream|dreaming|sleep|asleep|lost|memories|remember|forget|imagine|fantasy|sueno|recuerdo|sueños|sapna|sapne|khwaab|khwab|yaad|सपने|सपना|ख्वाब|याद|ਸੁਪਨੇ|ਯਾਦ")
        return result.mapValues {rules in rules.sorted{$0.pattern.count>$1.pattern.count}}
    }()
}
