import Foundation

/// The only ordinary words that may leave the Mac. Everything else in a statement is replaced before Claude
/// reads it. The list holds statement and money vocabulary, banks, fund houses, insurers and well-known
/// merchants. It deliberately leaves out place and address words (road, nagar, flat, society, city names)
/// and people's names. Adding a word here sends it to Claude, so add only words that can't identify anyone.
enum SafeWords {
    /// Words safe on their own (compared in upper case).
    static let words: Set<String> = {
        var w: Set<String> = []
        let lists = [statement, money, investing, insurance, banks, fundHouses, merchants, months, small, categories]
        for list in lists { for item in list.split(whereSeparator: { $0 == " " || $0 == "\n" }) { w.insert(item.uppercased()) } }
        for entry in Categorizer.builtIn {
            for phrase in entry.words { for part in phrase.split(separator: " ") where part.allSatisfy(\.isLetter) { w.insert(String(part)) } }
        }
        for c in Categorizer.spendingCategories + Categorizer.incomeCategories {
            for part in c.split(separator: " ") { w.insert(part.uppercased()) }
        }
        w.formUnion(Redactor.bankCodes)
        // Words that are also common names are safe only inside a known phrase (see `phrases`).
        w.subtract(phraseOnly)
        return w
    }()

    /// Words that are names as often as businesses: kept only as part of these phrases.
    static let phraseOnly: Set<String> = ["ADITYA", "BIRLA", "PARAG", "PARIKH", "MOTILAL", "OSWAL", "TATA", "BAJAJ", "MAHINDRA",
                                          "FRANKLIN", "TEMPLETON", "REDDY", "SUNDARAM", "MAX", "STAR", "NIVA", "BUPA", "SHRIRAM",
                                          "KOTAK", "MIRAE", "NIPPON", "QUANT", "NAVI", "SAMCO", "HELIOS", "WHITEOAK", "ROBECO",
                                          "INVESCO", "EDELWEISS", "BANDHAN", "BARODA", "PARIBAS", "MANULIFE", "CHOLAMANDALAM",
                                          "SAHARA", "JM", "ITI", "UNION", "INDUS", "INDUSIND", "MUTHOOT", "MANAPPURAM", "ADANI",
                                          "AMBUJA", "BHARTI", "GODREJ", "HERO", "HINDUSTAN", "INFOSYS", "WIPRO", "VEDANTA", "DIVI",
                                          "SUN", "LUPIN", "CIPLA", "ASIAN", "PIDILITE", "MARUTI", "SUZUKI", "EICHER", "TITAN",
                                          "RELIANCE", "JIO", "ZEE", "DLF", "SOBHA", "BIRLASOFT", "AVENUE", "DMART"]

    /// Phrases whose words are all kept when they appear together.
    static let phrases: [[String]] = [
        "ADITYA BIRLA", "ADITYA BIRLA SUN LIFE", "PARAG PARIKH", "MOTILAL OSWAL", "TATA POWER", "TATA PLAY", "TATA AIA", "TATA MOTORS",
        "TATA STEEL", "TATA CAPITAL", "TATA MUTUAL", "TATA CONSULTANCY", "TATA SKY", "TATA CLIQ", "TATA NEU", "TATA AIG",
        "BAJAJ FINSERV", "BAJAJ ALLIANZ", "BAJAJ FINANCE", "BAJAJ AUTO", "MAHINDRA MANULIFE", "KOTAK MAHINDRA", "KOTAK SECURITIES",
        "KOTAK NEO", "KOTAK LIFE", "FRANKLIN TEMPLETON", "DR REDDY", "SUNDARAM MUTUAL", "MAX LIFE", "MAX HEALTHCARE", "STAR HEALTH",
        "NIVA BUPA", "SHRIRAM FINANCE", "MIRAE ASSET", "NIPPON INDIA", "QUANT MUTUAL", "NAVI MUTUAL", "SAMCO MUTUAL", "HELIOS MUTUAL",
        "WHITEOAK CAPITAL", "CANARA ROBECO", "INVESCO INDIA", "EDELWEISS MUTUAL", "BANDHAN MUTUAL", "BANDHAN BANK", "BANK OF BARODA",
        "BARODA BNP PARIBAS", "CHOLAMANDALAM INVESTMENT", "JM FINANCIAL", "ITI MUTUAL", "UNION BANK", "UNION MUTUAL", "INDUSIND BANK",
        "MUTHOOT FINANCE", "MANAPPURAM FINANCE", "ADANI PORTS", "ADANI ENTERPRISES", "ADANI GREEN", "ADANI POWER", "BHARTI AIRTEL",
        "GODREJ CONSUMER", "GODREJ PROPERTIES", "HERO MOTOCORP", "HINDUSTAN UNILEVER", "HINDUSTAN AERONAUTICS", "INFOSYS LTD",
        "SUN PHARMA", "SUN PHARMACEUTICAL", "ASIAN PAINTS", "MARUTI SUZUKI", "EICHER MOTORS", "TITAN COMPANY", "RELIANCE INDUSTRIES",
        "RELIANCE RETAIL", "RELIANCE DIGITAL", "RELIANCE JIO", "RELIANCE TRENDS", "JIO FINANCIAL", "JIO MART", "AVENUE SUPERMARTS",
        "LUPIN LTD", "CIPLA LTD", "WIPRO LTD", "DIVI LABORATORIES", "PIDILITE INDUSTRIES", "VEDANTA LTD", "ZEE ENTERTAINMENT", "DLF LTD",
        "SOBHA LTD", "AMBUJA CEMENTS", "INDUS TOWERS",
    ].map { $0.split(separator: " ").map(String.init) }

    static let statement = """
    statement account accounts acct ac no number date dated dt value txn transaction transactions trans description particulars
    narration remarks details detail reference ref chq cheque check instrument withdrawal withdrawals deposit deposits debit debits
    credit credits dr cr balance balances opening closing available total totals summary period page pages of from to till upto
    branch ifsc micr code customer id type savings current regular sb ca od cc nomination nominee registered joint holder holders
    sole mode operation currency inr rs rupees usd dollar dollars amount amounts amt sr srno sl serial count brought forward carried
    report generated generation on at as per the and or for in by with this that is are was be been will shall may not any all
    each other others your you our we us please kindly dear sir madam mr mrs ms miss shri smt  dr name address email mail
    mobile phone tel contact helpline toll free call visit www com website login online internet mobile banking net app
    important note notes notice terms conditions disclaimer computer system printed signature required does need
    statement's bank's yes no nil none na n a status active inactive closed open dormant frozen
    """

    static let money = """
    upi neft imps rtgs nach ach ecs mmt nfs atm atw nwd cash wdl withdrawal pos ecom inb ib mb bil inf trf transfer transfers
    fund funds payment payments pay paid paying payee payer received receive sent send refund refunds reversal reversed reverse
    charge charges chrg chgs fee fees gst igst cgst sgst tax taxes tds interest int intt pd paid cr dr credited debited
    salary pension pensions rent emi loan loans repayment repay installment instalment due dues overdue penalty penal late
    autopay mandate collect request requested merchant online wallet load topup recharge bill bills billpay order orders
    purchase purchases sale sales sell sold buy bought cashback reward rewards points offer clg clearing chq dep depo inward outward
    return returned bounce bounced dishonour self own transfer standing instruction si sweep fd rd ppf nps epf epfo sukanya
    deposit maturity matured premature renewal renewed principal tenure months years days annual monthly quarterly yearly half
    cumulative simple compound rate rates roi percent pct apr limit sanction sanctioned disbursed disbursement outstanding
    card cards credit debit visa mastercard rupay amex statement minimum due spend spends spending
    gift gifts donation donations family friend friends household home house expenses expense misc miscellaneous others
    """

    static let investing = """
    mutual fund funds scheme schemes plan plans option options direct regular growth idcw dividend dividends payout reinvestment
    reinvest bonus split units unit nav navs folio folios isin amc amfi arn euin registrar transfer agent cams kfintech kfin
    karvy cdsl nsdl dp depository participant demat dematerialised beneficiary bo client ucc trading broker brokerage
    contract note notes equity equities debt hybrid liquid overnight ultra short duration medium long term gilt corporate bond
    bonds money market arbitrage balanced advantage aggressive conservative multi asset allocation dynamic flexi flexicap cap
    large largecap mid midcap small smallcap micro microcap value contra focused focus sectoral thematic index indices etf etfs
    fof nifty sensex bse nse next banking psu infrastructure pharma healthcare technology tech consumption manufacturing
    momentum quality low volatility alpha equal weight elss tax saver saving retirement children childrens international global
    us usa nasdaq nyse s p dow jones gold silver commodity commodities sovereign sgb reit invit
    systematic investment sip stp swp switch in out redemption redeem redeemed purchase additional new fresh lumpsum lump sum
    allotment allotted allocated subscription application amount cost invested investment investments market price prices
    valuation value current gain gains loss losses profit realised realized unrealised unrealized xirr cagr return returns
    holding holdings portfolio statement consolidated cas ecas transaction cum position positions quantity qty shares share
    stock stocks security securities scrip symbol series face pledge pledged free locked lock lockin exchange settlement
    traded trade trades buy sell intraday delivery margin stt stamp duty sebi turnover charges exit load entry expense ratio
    """

    static let insurance = """
    insurance insurer insured policy policies policyholder proposer life term health medical mediclaim motor vehicle car bike
    two wheeler four home travel personal accident critical illness cover coverage sum assured sumassured premium premiums
    renewal lapse lapsed surrender bonus fund value ulip endowment money back pension annuity rider riders claim claims
    settled tpa cashless hospitalisation hospitalization deductible co pay copay waiting no claim ncb idv lic
    """

    static let banks = """
    bank banks banking state india indian sbi hdfc icici axis kotak canara punjab national pnb bob baroda union overseas central
    federal idfc first yes indusind rbl dbs hsbc citi citibank standard chartered scb au equitas  bandhan karnataka 
     south city cooperative co operative cosmos  paytm payments airtel jio fino post office ippb idbi uco iob
     mercantile    csb    esaf 
    """

    static let fundHouses = """
    axis hdfc icici prudential sbi nippon kotak uti mirae dsp tata franklin templeton edelweiss quant pgim invesco canara robeco
    hsbc sundaram baroda bnp paribas mahindra manulife union lic jm navi whiteoak helios iti trust samco bajaj finserv groww zerodha
    old bridge shriram motilal oswal parag parikh aditya birla sun life asset management company ltd limited pvt private
    """

    static let merchants = """
    amazon flipkart myntra ajio nykaa meesho snapdeal croma swiggy zomato zepto blinkit bigbasket instamart dunzo dmart jiomart
    uber ola rapido irctc makemytrip goibibo cleartrip yatra redbus indigo vistara akasa spicejet airindia air fastag
    netflix spotify hotstar disney prime youtube google apple microsoft adobe linkedin bookmyshow pvr inox
    airtel vodafone vi bsnl jio act hathway tataplay dth bescom msedcl bses kseb tneb tangedco mahadiscom adani torrent
    indane bharatgas hp hpcl iocl bpcl shell petrol diesel fuel
    phonepe paytm gpay googlepay razorpay cashfree billdesk payu ccavenue cred mobikwik freecharge amazonpay
    zerodha groww upstox coin smallcase kuvera indmoney paytmmoney etmoney
    starbucks dominos mcdonalds kfc pizza burger subway haldiram haldirams barbeque chaayos
    apollo medplus pharmeasy netmeds practo tata1mg
    decathlon ikea pepperfry urbanclap urban company lenskart titan tanishq  caratlane
    """

    static let months = """
    jan feb mar apr may jun jul aug sep sept oct nov dec january february march april june july august september october
    november december mon tue wed thu fri sat sun monday tuesday wednesday thursday friday saturday sunday am pm ist
    """

    static let small = """
    a an the of and or to in on at by for from with as is are be no yes not it its this that these those than then there
    here who what when where which how why do does did done can could would should one two three four five six seven eight nine
    ten first second third last next new old up down over under per via vs etc ie eg ok
    """

    static let categories = """
    groceries food shopping bills internet fuel travel rent health education insurance investments payments cash fees charges
    gifts family entertainment home taxes other income dividends refunds sold business received transfer
    """
}
