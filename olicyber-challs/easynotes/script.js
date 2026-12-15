        let notes = []

        function loadNote() {
            const id = parseInt(location.hash.substring(1))

            if (!isNaN(id)) {

                fetch('/api/note/' + notes[id].noteid,)
                    .then(r => r.json()
                        .then(j => {
                            const el = document.getElementById('content')
                            if (j.error !== undefined) {
                                el.innerText = j.error
                            } else {
                                el.innerText = j.content
                            }
                        })
                        .catch(e => alert(e))
                    ).catch(e => alert(e))
            }

        }
        fetch('/api/notes').then(
            r => r.json()
        ).then(
            r => {
                notes = r
                
                if (notes.length === 0) {
                    document.getElementById("content").innerText = "Non hai ancora inserito nessuna nota!"
                    return
                }

                for (let i = notes.length-1; i >= 0; i--) {
                    document.getElementById("prevli").insertAdjacentHTML(
                        "afterend", `<li class="page-item"><a class="page-link" href="#${i}">${i+1}</a></li>`
                    )                    
                }

                
                window.onhashchange = loadNote
                if (location.hash === '') {
                    location.hash = '0'
                } else {
                    loadNote()
                }

                document.getElementById('next').addEventListener('click', () => {
                    location.hash = (parseInt(location.hash.substring(1)) + 1) % notes.length
                })

                document.getElementById('prev').addEventListener('click', () => {
                    location.hash = (parseInt(location.hash.substring(1)) - 1) % notes.length
                })
            }
        )


    
