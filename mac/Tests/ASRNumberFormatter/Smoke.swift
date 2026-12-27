import Foundation

@main struct ASRNumberFormatterSmoke {
    static func main(){
        let cases:[(String,String)]=[
            ("电话零一三八零零九二","电话01380092"),
            ("验证码是零零幺二三四","验证码是001234"),
            ("编号：零零二一","编号：0021"),
            ("零一二三","0123"),("验证马氏零一二三","验证马氏0123"),("请记录幺二三四","请记录1234"),("三三两两","三三两两"),("一二三四五花八门","一二三四五花八门"),("零一二三点四点五","零一二三点四点五"),(" 零一二三。 "," 0123。 "),(" ZERO ONE TWO THREE "," 0123 "),("One two three.","123."),("二零二六年十二月二十七日","2026年12月27日"),
            ("三点一四","3.14"),("负零点五","-0.5"),
            ("三十岁，五百毫克","30岁，500毫克"),("今天负五度","今天-5度"),("1 2 3","1 2 3"),
            ("今天八点钟","今天8点钟"),("下午三点五分","下午3点5分"),
            ("百分之三十五","35%"),("百分之三点五","3.5%"),("下午三点十五分","下午3点15分"),("一点一滴","一点一滴"),
            ("一百零二","102"),("一百二十","120"),("一百二","一百二"),
            ("一点二点三","一点二点三"),("版本一点二点三","版本1.2.3"),
            ("一点都不","一点都不"),("万一","万一"),
            ("一心一意","一心一意"),("一年一度","一年一度"),
            ("一分为二","一分为二"),("一日千里","一日千里"),
            ("三分之一","三分之一"),("五花八门","五花八门"),
            ("零食和一些水果","零食和一些水果"),
            ("one two three","123"),
            ("phone number zero one two three zero four","phone number 012304"),
            ("verification code zero zero eight two","verification code 0082"),
            ("one hundred and twenty-three","123"),
            ("three point five","3.5"),("negative zero point five","-0.5"),
            ("room 101","room 101"),("I need twenty one files","I need 21 files"),
            ("one of those","one of those"),("one another","one another"),("one day I will go","one day I will go"),
            ("stone and someone","stone and someone"),
            ("给我打开 API version two point five","给我打开 API version 2.5"),
            ("请设置五百毫秒 and two seconds","请设置500毫秒 and 2 seconds"),
            ("请打开 1080P GPU 101","请打开 1080P GPU 101"),
            ("December twenty seventh","December 27"),("May first","May 1"),("you may first check","you may first check"),("密码一二三四十","密码一二三四十"),
            ("December thirty second","December thirty second"),("一共二十","一共20"),("总共负三","总共-3"),
            ("版本1.2.3","版本1.2.3"),("2026年12月27日","2026年12月27日"),
            ("保留表情🌿和空格","保留表情🌿和空格")
        ]
        var failures=0
        for (input,wanted) in cases {
            let got=ASRNumberFormatter.normalize(input)
            if got != wanted {print("FAIL:",input,"=>",got,"expected",wanted);failures+=1}
            else if ASRNumberFormatter.normalize(got) != got {print("NOT IDEMPOTENT:",got);failures+=1}
        }
        print("ITN total:",cases.count,"failures:",failures)
        exit(Int32(failures != 0 ? 1:0))
    }
}
